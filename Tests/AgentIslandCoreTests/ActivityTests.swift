import Foundation
import SQLite3
import Testing
@testable import AgentIslandCore

private func feed(_ records: [String], into transcript: inout Transcript) {
    for record in records { transcript.consume(Data(record.utf8)[...]) }
}

@Test func codexTurnIsIsolatedFromEarlierCompletion() {
    var transcript = Transcript(kind: .codex, fallbackID: "file")
    feed([
        #"{"type":"session_meta","payload":{"id":"test","cwd":"/dev/Project","source":"vscode","originator":"Codex Desktop"}}"#,
        #"{"timestamp":"2026-12-10T10:00:00.000Z","type":"event_msg","payload":{"type":"task_started","turn_id":"next"}}"#,
        #"{"timestamp":"2026-12-10T10:00:01.000Z","type":"event_msg","payload":{"type":"task_complete","turn_id":"previous"}}"#,
        #"{"timestamp":"2026-12-10T10:00:02.000Z","type":"response_item","payload":{"type":"function_call","name":"update_plan","call_id":"p","arguments":"{\"plan\":[{\"step\":\"Read\",\"status\":\"completed\"},{\"step\":\"Build\",\"status\":\"in_progress\"}]}"}}"#,
        #"{"timestamp":"2026-12-10T10:00:03.000Z","type":"event_msg","payload":{"type":"exec_approval_request"}}"#
    ], into: &transcript)
    #expect(transcript.activity?.phase == .waiting)
    #expect(transcript.activity?.project == "Project")
    #expect(transcript.activity?.client == "桌面")
    #expect(transcript.activity?.plan == Plan(done: 1, total: 2, current: "Build"))
    feed([#"{"timestamp":"2026-12-10T10:00:04.000Z","type":"event_msg","payload":{"type":"turn_aborted","turn_id":"next"}}"#], into: &transcript)
    #expect(transcript.activity?.phase == .stopped)
}

@Test func claudeToolResultDoesNotStartAnotherTurn() {
    var transcript = Transcript(kind: .claude, fallbackID: "file")
    feed([
        #"{"timestamp":"2026-12-10T10:00:00.000Z","type":"user","sessionId":"test","cwd":"/dev/Project","entrypoint":"claude-desktop","message":{"role":"user","content":"Task"}}"#,
        #"{"timestamp":"2026-12-10T10:00:01.000Z","type":"assistant","message":{"role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"Bash","input":{"command":"swift test"}}]}}"#
    ], into: &transcript)
    let started = transcript.activity?.started
    #expect(transcript.activity?.stage == .testing)
    feed([
        #"{"timestamp":"2026-12-10T10:00:02.000Z","type":"user","message":{"role":"user","content":[{"type":"tool_result"}]}}"#,
        #"{"timestamp":"2026-12-10T10:00:03.000Z","type":"assistant","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Done"}]}}"#
    ], into: &transcript)
    #expect(transcript.activity?.started == started)
    #expect(transcript.activity?.phase == .completed)
}

@Test func olderActiveRecordBecomesUnconfirmed() {
    let start = Date()
    let activity = Activity(id: "test", agent: .codex, started: start)
    #expect(activity.visible(at: start.addingTimeInterval(120))?.phase == .running)
    #expect(activity.visible(at: start.addingTimeInterval(31 * 60))?.phase == .unconfirmed)
    #expect(activity.visible(at: start.addingTimeInterval(9 * 3600)) == nil)
}

@Test func monitorFollowsABufferedRecordAcrossReads() async throws {
    let directory = testDirectory.appending(path: "AgentIslandTests-\(UUID())")
    var paths = LocalPaths(home: directory)
    let root = directory.appending(path: "sessions")
    paths.codex = root
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = root.appending(path: "rollout-test.jsonl")
    let now = Date()
    let stamp = ISO8601DateFormatter().string(from: now)
    let first = """
        {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"task_started","turn_id":"test"}}
        """ + "\n"
    let end = """
        {"timestamp":"\(stamp)","type":"event_msg","payload":{"type":"task_complete","turn_id":"test"}}
        """ + "\n"
    try Data((first + end.prefix(35)).utf8).write(to: file)

    let monitor = LocalMonitor(paths: paths)
    let active = await monitor.refresh(now: now)
    #expect(active.live.first?.phase == .running)
    let writer = try FileHandle(forWritingTo: file)
    try writer.seekToEnd()
    try writer.write(contentsOf: Data(end.dropFirst(35).utf8))
    try writer.close()
    let done = await monitor.refresh(now: now.addingTimeInterval(1))
    #expect(done.live.isEmpty)
    #expect(done.recent.first?.phase == .completed)
}

@Test func openCodeTracksOnlyTheCurrentBusyIdleCycle() throws {
    let dir = testDirectory.appending(path: "AgentIslandDB-\(UUID())")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "opencode.db")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let sql = """
        CREATE TABLE session_v2 (id TEXT, directory TEXT, title TEXT, time_created INTEGER,
          time_busy INTEGER, time_idle INTEGER, idle_outcome TEXT, time_suspended INTEGER,
          parent_id TEXT, time_archived INTEGER);
        CREATE TABLE session_message (id TEXT, session_id TEXT, seq INTEGER, type TEXT, data TEXT, time_updated INTEGER);
        CREATE TABLE session_part (message_id TEXT, ordinal INTEGER, type TEXT, data TEXT, time_updated INTEGER);
        CREATE TABLE todo (session_id TEXT, time_updated INTEGER, content TEXT, status TEXT, position INTEGER);
        INSERT INTO session_v2 VALUES ('test', '/dev/Project', 'Fixture', 1799990000000,
          1799999997000, 1799999990000, 'succeeded', 1799999997000, NULL, NULL);
        INSERT INTO session_message VALUES ('msg', 'test', 2, 'assistant', '{}', 1799999998000);
        INSERT INTO session_part VALUES ('msg', 0, 'tool', '{"name":"bash","state":{"status":"running"}}', 1799999998000);
        """
    try writeDB(file, sql)
    var store = OpenCodeStore()
    let (running, state) = store.read(file, now: now)
    #expect(state == .connected)
    #expect(running.first?.phase == .running)
    #expect(running.first?.stage == .executing)
    try writeDB(file, "UPDATE session_v2 SET time_idle = 1800000000000, idle_outcome = 'interrupted'")
    let (finished, _) = store.read(file, now: now)
    #expect(finished.first?.phase == .stopped)
}

private func writeDB(_ path: URL, _ sql: String) throws {
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open(path.path, &db) == SQLITE_OK,
          sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
}

private let testDirectory = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appending(path: ".build")

@Test func hoverDebouncesCrossingsAndCanCloseAfterLeaving() {
    var dwell = HoverDwell()
    #expect(dwell.change(previewing: false, pointerInside: true, now: 1) == nil)
    #expect(dwell.change(previewing: false, pointerInside: false, now: 1.04) == nil)
    #expect(dwell.change(previewing: false, pointerInside: true, now: 1.06) == nil)
    #expect(dwell.change(previewing: false, pointerInside: true, now: 1.12) == nil)
    #expect(dwell.change(previewing: false, pointerInside: true, now: 1.14) == true)
    #expect(dwell.change(previewing: true, pointerInside: false, now: 2) == nil)
    #expect(dwell.change(previewing: true, pointerInside: true, now: 2.06) == nil)
    #expect(dwell.change(previewing: true, pointerInside: false, now: 2.1) == nil)
    #expect(dwell.change(previewing: true, pointerInside: false, now: 2.23) == false)
}
