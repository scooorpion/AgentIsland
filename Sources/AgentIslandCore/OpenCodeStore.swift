import Foundation
import SQLite3

struct OpenCodeStore {
    private var last: [Activity] = []
    private var lastRead: Date?

    mutating func read(_ file: URL, now: Date) -> ([Activity], SourceState) {
        guard FileManager.default.fileExists(atPath: file.path) else {
            last = []
            lastRead = nil
            return ([], .missing)
        }
        var db: OpaquePointer?
        let code = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        defer { sqlite3_close(db) }
        do {
            guard code == SQLITE_OK, let db else { throw DatabaseError.read }
            sqlite3_busy_timeout(db, 80)
            let tables = try query(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('session_v2', 'session')")
            let names = Set(tables.compactMap { $0[0] })
            let cutoff = milliseconds(now.addingTimeInterval(-8 * 3600))
            try execute(db, "BEGIN DEFERRED")
            defer { try? execute(db, "ROLLBACK") }
            if names.contains("session_v2") {
                last = try current(db, cutoff: cutoff)
            } else if names.contains("session") {
                last = try legacy(db, cutoff: cutoff)
            } else {
                return ([], .unsupported)
            }
            lastRead = now
            return (last, .connected)
        } catch {
            if let lastRead, now.timeIntervalSince(lastRead) < 10 { return (last, .unreadable) }
            return ([], .unreadable)
        }
    }

    private func current(_ db: OpaquePointer, cutoff: Int64) throws -> [Activity] {
        let sessions = try query(db, """
            SELECT s.id, s.directory, s.title, s.time_created, s.time_busy, s.time_idle,
                   s.idle_outcome
            FROM session_v2 s
            WHERE s.parent_id IS NULL AND s.time_archived IS NULL
              AND (s.time_busy >= ?1 OR s.time_idle >= ?1)
            ORDER BY max(coalesce(s.time_busy, 0), coalesce(s.time_idle, 0)) DESC
            LIMIT 64
            """, [String(cutoff)])
        return try sessions.compactMap { row in
            guard let id = row[0], let started = date(row[4]) ?? date(row[3]) else { return nil }
            let idle = date(row[5])
            if let idle, idle >= started {
                let phase: Phase
                switch row[6] {
                case "succeeded": phase = .completed
                case "failed": phase = .failed
                case "interrupted": phase = .stopped
                default: phase = .unconfirmed
                }
                return Activity(id: id, agent: .openCode, cwd: row[1], title: title(row[2]),
                                phase: phase, stage: nil, started: started, updated: idle)
            }
            guard row[4] != nil else { return nil }
            let part = try query(db, """
                SELECT p.type, json_extract(p.data, '$.name'), json_extract(p.data, '$.state.status'), p.time_updated
                FROM session_part p JOIN session_message m ON m.id = p.message_id
                WHERE m.id = (SELECT id FROM session_message WHERE session_id = ?1 AND type = 'assistant'
                              ORDER BY seq DESC LIMIT 1) AND p.time_updated >= ?2
                ORDER BY p.ordinal DESC LIMIT 1
                """, [id, String(milliseconds(started))]).first
            let message = try query(db, """
                SELECT json_extract(data, '$.content[#-1].type'), json_extract(data, '$.content[#-1].name'), time_updated
                FROM session_message WHERE session_id = ?1 AND type = 'assistant' AND time_updated >= ?2
                ORDER BY seq DESC LIMIT 1
                """, [id, String(milliseconds(started))]).first
            let touched = max(part.flatMap { date($0[3]) } ?? started, message.flatMap { date($0[2]) } ?? started)
            let tool = part?[1] ?? message?[1]
            let stage = stage(part?[0] ?? message?[0], tool: tool)
            let needsInput = part?[0] == "tool" && ["pending", "running", "streaming"].contains(part?[2] ?? "")
                && ["question", "askuserquestion"].contains(tool?.lowercased() ?? "")
            return Activity(id: id, agent: .openCode, cwd: row[1], title: title(row[2]),
                            phase: needsInput ? .waiting : .running, stage: stage, started: started,
                            updated: touched, plan: plan(db, id: id, after: started))
        }
    }

    private func legacy(_ db: OpaquePointer, cutoff: Int64) throws -> [Activity] {
        let sessions = try query(db, """
            SELECT id, directory, title FROM session
            WHERE parent_id IS NULL AND time_archived IS NULL AND time_updated >= ?1
            ORDER BY time_updated DESC LIMIT 64
            """, [String(cutoff)])
        return try sessions.compactMap { row in
            guard let id = row[0] else { return nil }
            let recent = try query(db, """
                SELECT id, time_created, time_updated, json_extract(data, '$.role'),
                       json_extract(data, '$.finish'), json_type(data, '$.error')
                FROM message WHERE session_id = ?1 ORDER BY time_created DESC, id DESC LIMIT 1
                """, [id])
            guard let message = recent.first, let mid = message[0], let created = date(message[1]) else { return nil }
            let user = try query(db, """
                SELECT time_created FROM message WHERE session_id = ?1 AND json_extract(data, '$.role') = 'user'
                ORDER BY time_created DESC LIMIT 1
                """, [id]).first
            let started = user.flatMap { date($0[0]) } ?? created
            let updated = date(message[2]) ?? created
            let finish = message[4]
            let phase: Phase
            if message[5] == "object" || finish == "error" { phase = .failed }
            else if message[3] == "assistant", let finish, finish != "tool-calls", finish != "unknown" { phase = .completed }
            else { phase = .running }
            let part = try query(db, """
                SELECT json_extract(data, '$.type'), json_extract(data, '$.tool'), time_updated
                FROM part WHERE message_id = ?1 ORDER BY time_updated DESC, id DESC LIMIT 1
                """, [mid]).first
            let touched = max(updated, part.flatMap { date($0[2]) } ?? updated)
            return Activity(id: id, agent: .openCode, cwd: row[1], title: title(row[2]), phase: phase,
                            stage: phase.isLive ? stage(part?[0], tool: part?[1]) : nil,
                            started: started, updated: touched, plan: phase.isLive ? plan(db, id: id, after: started) : nil)
        }
    }

    private func stage(_ type: String?, tool: String?) -> Stage {
        switch type {
        case "tool": Stage.from(tool: tool)
        case "text": .writing
        case "patch": .editing
        default: .thinking
        }
    }

    private func plan(_ db: OpaquePointer, id: String, after: Date) -> Plan? {
        guard let tasks = try? query(db, """
            SELECT content, status FROM todo WHERE session_id = ?1 AND time_updated >= ?2 ORDER BY position
            """, [id, String(milliseconds(after))]), !tasks.isEmpty else { return nil }
        return Plan(done: tasks.filter { $0[1] == "completed" }.count, total: tasks.count,
                    current: clean(tasks.first { $0[1] == "in_progress" }?[0]))
    }

    private func title(_ text: String?) -> String? {
        if text?.hasPrefix("New session - ") == true { return nil }
        return clean(text)
    }

    private func date(_ raw: String?) -> Date? {
        guard let raw, let time = Double(raw), time > 0 else { return nil }
        return Date(timeIntervalSince1970: time / 1000)
    }

    private func milliseconds(_ date: Date) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }

    private enum DatabaseError: Error { case read }

    private func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw DatabaseError.read }
    }

    private func query(_ db: OpaquePointer, _ sql: String, _ args: [String] = []) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw DatabaseError.read }
        defer { sqlite3_finalize(statement) }
        for (index, value) in args.enumerated() {
            if let number = Int64(value) {
                sqlite3_bind_int64(statement, Int32(index + 1), number)
            } else {
                sqlite3_bind_text(statement, Int32(index + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
        var result: [[String?]] = []
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            result.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) }
            })
            code = sqlite3_step(statement)
        }
        guard code == SQLITE_DONE else { throw DatabaseError.read }
        return result
    }
}
