import Foundation

public struct LocalPaths: Sendable {
    var codex: URL
    var claude: URL
    var openCode: URL
    var bridge: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                environment: [String: String] = ProcessInfo.processInfo.environment) {
        func base(_ key: String, _ relative: String) -> URL {
            guard let path = environment[key], !path.isEmpty else { return home.appending(path: relative) }
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        codex = base("CODEX_HOME", ".codex").appending(path: "sessions")
        claude = base("CLAUDE_CONFIG_DIR", ".claude").appending(path: "projects")
        let share = base("XDG_DATA_HOME", ".local/share")
        openCode = share.appending(path: "opencode/opencode.db")
        bridge = base("AGENT_ISLAND_EVENTS", "Library/Application Support/Agent Island/events.jsonl")
    }
}

private struct FileReader {
    private static let readLimit = 4 * 1024 * 1024
    private static let lineLimit = 2 * 1024 * 1024
    var transcript: Transcript
    private var offset: UInt64 = 0
    private var pending = Data()
    private var dropping = false
    private var inode: UInt64?

    init(kind: TranscriptKind, id: String) {
        transcript = Transcript(kind: kind, fallbackID: id)
    }

    mutating func read(_ file: URL, size: UInt64, identity: UInt64) throws {
        let reset = inode != identity || size < offset
        guard reset || size > offset else { return }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }

        if reset {
            transcript = Transcript(kind: transcript.kind, fallbackID: transcript.fallbackID)
            offset = size > Self.readLimit ? size - UInt64(Self.readLimit) : 0
            dropping = offset > 0
            pending.removeAll()
            if dropping, transcript.kind == .codex,
               let header = try handle.read(upToCount: 128 * 1024),
               let newline = header.firstIndex(of: 10) {
                transcript.consume(header[..<newline])
            }
        }
        try handle.seek(toOffset: offset)
        guard let bytes = try handle.read(upToCount: Self.readLimit), !bytes.isEmpty else {
            inode = identity
            return
        }
        var start = bytes.startIndex
        for end in bytes.indices where bytes[end] == 10 {
            if !dropping, pending.count + end - start <= Self.lineLimit {
                if pending.isEmpty {
                    transcript.consume(bytes[start..<end])
                } else {
                    pending.append(bytes[start..<end])
                    transcript.consume(pending[...])
                }
            }
            pending.removeAll(keepingCapacity: true)
            dropping = false
            start = end + 1
        }
        if !dropping, pending.count + bytes.count - start <= Self.lineLimit {
            pending.append(bytes[start...])
        } else {
            pending.removeAll()
            dropping = true
        }
        offset += UInt64(bytes.count)
        inode = identity
    }
}

public actor LocalMonitor {
    private let paths: LocalPaths
    private let fm = FileManager.default
    private var readers: [URL: FileReader] = [:]
    private var known: [TranscriptKind: Set<URL>] = [:]
    private var discovered = Date.distantPast
    private var openCode = OpenCodeStore()
    private var codexTitles: [String: String] = [:]
    private var titlesModified: Date?

    public init(paths: LocalPaths = LocalPaths()) {
        self.paths = paths
    }

    public func refresh(now: Date = Date()) -> Snapshot {
        let discover = now.timeIntervalSince(discovered) >= 6
        var snapshot = Snapshot()
        if discover { refreshTitles() }
        let (codex, codexState) = transcripts(at: paths.codex, kind: .codex, now: now, discover: discover)
        let (claude, claudeState) = transcripts(at: paths.claude, kind: .claude, now: now, discover: discover)
        let (open, openState) = openCode.read(paths.openCode, now: now)
        let custom = bridgeEvents()
        snapshot.sources = [.codex: codexState, .claude: claudeState, .openCode: openState]
        if custom.present { snapshot.sources[.other] = custom.state }

        var latest: [String: Activity] = [:]
        for var item in codex + claude + open + custom.activities {
            if item.agent == .codex { item.title = codexTitles[item.id] }
            if let value = item.visible(at: now), latest[item.id].map({ $0.updated < value.updated }) ?? true {
                latest[item.id] = value
            }
        }
        snapshot.activities = latest.values.sorted {
            func rank(_ phase: Phase) -> Int {
                if phase == .waiting { return 0 }
                return phase.isLive ? 1 : 2
            }
            if rank($0.phase) == rank($1.phase) { return $0.updated > $1.updated }
            return rank($0.phase) < rank($1.phase)
        }
        if discover { discovered = now }
        return snapshot
    }

    private func transcripts(at root: URL, kind: TranscriptKind, now: Date, discover: Bool) -> ([Activity], SourceState) {
        do {
            _ = try root.resourceValues(forKeys: [.isDirectoryKey])
        } catch {
            return ([], (error as NSError).code == NSFileReadNoSuchFileError ? .missing : .unreadable)
        }

        var state = SourceState.connected
        if discover {
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .isDirectoryKey]
            var found = Set<URL>()
            // Claude's direct children contain the primary transcripts. Nested logs belong to subagents.
            let roots: [URL]
            if kind == .claude {
                do { roots = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) }
                catch { return ([], .unreadable) }
            } else {
                roots = [root]
            }
            for directory in roots {
                guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                let options: FileManager.DirectoryEnumerationOptions = kind == .claude
                    ? [.skipsHiddenFiles, .skipsSubdirectoryDescendants] : [.skipsHiddenFiles]
                guard let files = fm.enumerator(at: directory, includingPropertiesForKeys: Array(keys), options: options) else { continue }
                for case let file as URL in files {
                    guard file.pathExtension == "jsonl",
                          kind != .codex || file.lastPathComponent.hasPrefix("rollout-"),
                          let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                          let touched = info.contentModificationDate, now.timeIntervalSince(touched) < 8 * 3600 else { continue }
                    found.insert(file)
                }
            }
            for stale in (known[kind] ?? []).subtracting(found) { readers.removeValue(forKey: stale) }
            known[kind] = found
        }

        var activities: [Activity] = []
        for file in known[kind] ?? [] {
            do {
                let data = try read(file, kind: kind)
                if let value = data.activity { activities.append(value) }
            } catch {
                if (error as NSError).code != NSFileReadNoSuchFileError { state = .unreadable }
            }
        }
        return (activities, state)
    }

    private func read(_ file: URL, kind: TranscriptKind) throws -> Transcript {
        let attributes = try fm.attributesOfItem(atPath: file.path)
        let size = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        let identity = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        var reader = readers.removeValue(forKey: file) ?? FileReader(kind: kind, id: file.deletingPathExtension().lastPathComponent)
        defer { readers[file] = reader }
        try reader.read(file, size: size, identity: identity)
        return reader.transcript
    }

    private func refreshTitles() {
        let file = paths.codex.deletingLastPathComponent().appending(path: "session_index.jsonl")
        guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
              modified != titlesModified, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        let limit = UInt64(2 * 1024 * 1024)
        guard let end = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: end > limit ? end - limit : 0)) != nil,
              let data = try? handle.read(upToCount: Int(limit)) else { return }
        var names: [String: String] = [:]
        for bytes in data.split(separator: 10) {
            guard let record = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? JSONObject,
                  let id = record["id"] as? String, let name = clean(record["thread_name"] as? String) else { continue }
            names[Agent.codex.rawValue + ":" + id] = name
        }
        codexTitles = names
        titlesModified = modified
    }

    private func bridgeEvents() -> (activities: [Activity], present: Bool, state: SourceState) {
        guard fm.fileExists(atPath: paths.bridge.path) else {
            readers.removeValue(forKey: paths.bridge)
            return ([], false, .missing)
        }
        do {
            let events = try read(paths.bridge, kind: .bridge)
            return (Array(events.bridge.values), true, .connected)
        } catch {
            return ([], true, .unreadable)
        }
    }
}
