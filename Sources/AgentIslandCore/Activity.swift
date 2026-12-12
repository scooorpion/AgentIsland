import Foundation

public enum Agent: String, CaseIterable, Sendable, Codable {
    case codex = "Codex"
    case claude = "Claude Code"
    case openCode = "OpenCode"
    case other = "其他 Agent"

    public var icon: String {
        switch self {
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claude: "asterisk"
        case .openCode: "terminal"
        case .other: "waveform"
        }
    }
}

public enum Phase: String, Sendable, Codable {
    case running, waiting, completed, failed, stopped, unconfirmed

    public var isLive: Bool { self == .running || self == .waiting }

    public var label: String {
        switch self {
        case .running: "运行中"
        case .waiting: "需要你"
        case .completed: "已结束"
        case .failed: "出错了"
        case .stopped: "已停止"
        case .unconfirmed: "状态未确认"
        }
    }

    public var icon: String {
        switch self {
        case .running: "waveform"
        case .waiting: "hand.raised"
        case .completed: "checkmark"
        case .failed: "exclamationmark"
        case .stopped: "stop.fill"
        case .unconfirmed: "clock"
        }
    }
}

public enum Stage: String, Sendable, Codable {
    case thinking, reading, editing, executing, testing, writing, planning, tool

    public var label: String {
        switch self {
        case .thinking: "处理中"
        case .reading: "读取资料"
        case .editing: "修改文件"
        case .executing: "执行命令"
        case .testing: "运行检查"
        case .writing: "生成回复"
        case .planning: "更新计划"
        case .tool: "调用工具"
        }
    }

    static func from(tool: String?, command: String? = nil) -> Self {
        switch tool?.lowercased() {
        case "read", "glob", "grep", "webfetch", "websearch", "ls", "list", "read_file", "list_directory", "search":
            .reading
        case "edit", "write", "multiedit", "apply_patch", "filechange", "notebookedit":
            .editing
        case "update_plan", "todowrite", "taskcreate", "taskupdate":
            .planning
        case "bash", "shell", "local_shell", "terminal", "exec", "exec_command", "commandexecution", "execute":
            if let command, command.range(of: #"\b(pytest|swift test|npm test|pnpm test|go test|cargo test|xcodebuild test|npm run (test|lint|check))\b"#, options: .regularExpression) != nil {
                .testing
            } else {
                .executing
            }
        default: .tool
        }
    }
}

public struct Plan: Equatable, Sendable, Codable {
    public var done: Int
    public var total: Int
    public var current: String?
}

public struct Activity: Equatable, Sendable, Identifiable, Codable {
    public var id: String
    public var agent: Agent
    public var client: String?
    public var project: String?
    public var cwd: String?
    public var title: String?
    public var phase: Phase
    public var stage: Stage?
    public var started: Date
    public var updated: Date
    public var plan: Plan?

    public var subject: String { title ?? project ?? agent.rawValue }

    init(id: String, agent: Agent, client: String? = nil, cwd: String? = nil, title: String? = nil,
         phase: Phase = .running, stage: Stage? = .thinking, started: Date, updated: Date? = nil, plan: Plan? = nil) {
        self.id = agent.rawValue + ":" + id
        self.agent = agent
        self.client = client
        self.cwd = cwd
        if let cwd, !cwd.isEmpty {
            project = URL(fileURLWithPath: cwd).lastPathComponent
        }
        self.title = clean(title)
        self.phase = phase
        self.stage = stage
        self.started = started
        self.updated = updated ?? started
        self.plan = plan
    }

    mutating func set(_ phase: Phase, at time: Date, stage: Stage? = nil) {
        self.phase = phase
        self.stage = stage
        updated = max(updated, time)
    }

    func visible(at now: Date) -> Self? {
        let age = now.timeIntervalSince(updated)
        guard age < 8 * 3600 else { return nil }
        var result = self
        if phase.isLive && age > 30 * 60 {
            result.phase = .unconfirmed
            result.stage = nil
        }
        return result
    }
}

public enum SourceState: String, Sendable, Equatable {
    case connected, missing, unreadable, unsupported

    public var label: String {
        switch self {
        case .connected: "已连接"
        case .missing: "未发现本地会话"
        case .unreadable: "暂时无法读取"
        case .unsupported: "会话格式待接入"
        }
    }
}

public struct Snapshot: Sendable, Equatable {
    public var activities: [Activity] = []
    public var sources: [Agent: SourceState] = [:]

    public init() {}

    public var live: [Activity] { activities.filter { $0.phase.isLive } }
    public var recent: [Activity] { activities.filter { !$0.phase.isLive } }
}

typealias JSONObject = [String: Any]

func clean(_ text: String?, limit: Int = 128) -> String? {
    guard let text else { return nil }
    let firstLine = text.split(whereSeparator: \.isNewline).first ?? ""
    let result = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !result.isEmpty else { return nil }
    return result.count <= limit ? result : String(result.prefix(limit)) + "…"
}

func object(_ value: String?) -> JSONObject? {
    guard let value else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? JSONObject
}
