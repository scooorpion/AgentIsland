import Foundation

enum TranscriptKind { case codex, claude, bridge }

struct Transcript {
    let kind: TranscriptKind
    let fallbackID: String
    let dates = ISO8601DateFormatter()
    var activity: Activity?
    var bridge: [String: Activity] = [:]
    private var cwd: String?
    private var id: String?
    private var client: String?
    private var claudeTitle: String?
    private var isChild = false
    private var turnID: String?
    private var pending: [String: Stage] = [:]

    init(kind: TranscriptKind, fallbackID: String) {
        self.kind = kind
        self.fallbackID = fallbackID
        dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    mutating func consume(_ line: Data.SubSequence) {
        guard let record = (try? JSONSerialization.jsonObject(with: Data(line))) as? JSONObject,
              let type = record["type"] as? String else { return }
        switch kind {
        case .codex: codex(record, type: type)
        case .claude: claude(record, type: type)
        case .bridge: custom(record, type: type)
        }
    }

    private func timestamp(_ value: Any?) -> Date? {
        guard let value = value as? String else { return nil }
        return dates.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private mutating func codex(_ record: JSONObject, type: String) {
        guard let payload = record["payload"] as? JSONObject else { return }
        if type == "session_meta" {
            id = (payload["id"] ?? payload["session_id"]) as? String
            cwd = payload["cwd"] as? String
            isChild = payload["parent_thread_id"] is String || (payload["source"] as? JSONObject)?["subagent"] != nil
            switch payload["source"] as? String {
            case "cli", "exec": client = "CLI"
            case "vscode" where (payload["originator"] as? String)?.lowercased().contains("desktop") == true:
                client = "桌面"
            default: break
            }
            return
        }
        guard !isChild, let at = timestamp(record["timestamp"]) else { return }
        let event = payload["type"] as? String
        if type == "event_msg" {
            switch event {
            case "task_started", "turn_started":
                pending.removeAll()
                turnID = payload["turn_id"] as? String
                activity = Activity(id: id ?? fallbackID, agent: .codex, client: client, cwd: cwd, started: at)
            case "task_complete", "turn_complete", "turn_aborted":
                let completedID = payload["turn_id"] as? String
                guard turnID == nil || completedID == nil || completedID == turnID else { return }
                if activity == nil { activity = Activity(id: id ?? fallbackID, agent: .codex, client: client, cwd: cwd, started: at) }
                let phase: Phase = event == "turn_aborted" ? .stopped : ((payload["status"] as? String) == "failed" ? .failed : .completed)
                pending.removeAll()
                activity?.set(phase, at: at)
            case "error" where payload["codex_error_info"] != nil:
                if activity?.phase.isLive == true { activity?.set(.failed, at: at) }
            case "exec_approval_request", "apply_patch_approval_request", "request_user_input", "request_permissions", "elicitation_request":
                if activity?.phase.isLive == true { activity?.set(.waiting, at: at) }
            case "item_started":
                if activity?.phase.isLive == true, let item = payload["item"] as? JSONObject {
                    activity?.set(.running, at: at, stage: Stage.from(tool: item["type"] as? String))
                }
            case "item_completed":
                if activity?.phase.isLive == true, let item = payload["item"] as? JSONObject {
                    switch item["type"] as? String {
                    case "AgentMessage": activity?.set(.running, at: at, stage: .writing)
                    case "Reasoning", "UserMessage": activity?.set(.running, at: at, stage: .thinking)
                    default: activity?.set(.running, at: at, stage: pending.values.first ?? .thinking)
                    }
                }
            default: break
            }
        } else if type == "turn_context", let context = payload["cwd"] as? String, activity?.cwd == nil {
            cwd = context
            activity?.cwd = context
            activity?.project = URL(fileURLWithPath: context).lastPathComponent
        } else if type == "response_item", activity?.phase.isLive == true {
            switch event {
            case "function_call", "custom_tool_call", "local_shell_call":
                let name = payload["name"] as? String ?? event
                let call = payload["call_id"] as? String
                let args = object(payload["arguments"] as? String)
                let stage = Stage.from(tool: name, command: args?["cmd"] as? String ?? args?["command"] as? String)
                if let call { pending[call] = stage }
                if name == "update_plan", let steps = args?["plan"] as? [JSONObject], !steps.isEmpty {
                    let done = steps.filter { $0["status"] as? String == "completed" }.count
                    let current = steps.first { $0["status"] as? String == "in_progress" }
                    activity?.plan = Plan(done: done, total: steps.count, current: clean(current?["step"] as? String))
                }
                activity?.set(.running, at: at, stage: stage)
            case "function_call_output", "custom_tool_call_output":
                if let call = payload["call_id"] as? String { pending.removeValue(forKey: call) }
                activity?.set(.running, at: at, stage: pending.values.first ?? .thinking)
            case "message" where payload["role"] as? String == "assistant":
                activity?.set(.running, at: at, stage: .writing)
            case "reasoning":
                activity?.set(.running, at: at, stage: .thinking)
            default: break
            }
        }
    }

    private mutating func claude(_ record: JSONObject, type: String) {
        if type == "custom-title" {
            claudeTitle = clean(record["customTitle"] as? String)
            activity?.title = claudeTitle
            return
        }
        guard record["isSidechain"] as? Bool != true, let at = timestamp(record["timestamp"]) else { return }
        let message = record["message"] as? JSONObject
        let blocks = message?["content"] as? [JSONObject] ?? []
        let actualID = record["sessionId"] as? String ?? id ?? fallbackID
        id = actualID
        cwd = record["cwd"] as? String ?? cwd
        if let entry = record["entrypoint"] as? String {
            client = entry == "claude-desktop" ? "桌面" : (entry == "cli" || entry == "sdk-cli" ? "CLI" : client)
        }
        switch type {
        case "user":
            guard record["isMeta"] as? Bool != true else { return }
            if blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
                activity?.set(.running, at: at, stage: .thinking)
            } else if message?["content"] is String || blocks.contains(where: { ["text", "image", "document"].contains($0["type"] as? String ?? "") }) {
                activity = Activity(id: actualID, agent: .claude, client: client, cwd: cwd, title: claudeTitle, started: at)
            }
        case "assistant":
            if activity == nil { activity = Activity(id: actualID, agent: .claude, client: client, cwd: cwd, title: claudeTitle, started: at) }
            if record["isApiErrorMessage"] as? Bool == true {
                activity?.set(.failed, at: at)
            } else if let tool = blocks.last(where: { $0["type"] as? String == "tool_use" }) {
                let name = tool["name"] as? String
                let stage = Stage.from(tool: name, command: (tool["input"] as? JSONObject)?["command"] as? String)
                activity?.set(name == "AskUserQuestion" ? .waiting : .running, at: at, stage: stage)
            } else if message?["stop_reason"] as? String == "end_turn" || message?["stop_reason"] as? String == "stop_sequence" {
                activity?.set(.completed, at: at)
            } else if activity?.phase.isLive == true {
                let stage: Stage = blocks.contains { $0["type"] as? String == "text" } ? .writing : .thinking
                activity?.set(.running, at: at, stage: stage)
            }
        case "system":
            switch record["subtype"] as? String {
            case "turn_duration":
                if activity?.phase.isLive == true { activity?.set(.completed, at: at) }
            case "api_error":
                if activity?.phase.isLive == true { activity?.set(.running, at: at, stage: .thinking) }
            default: break
            }
        default: break
        }
    }

    private mutating func custom(_ record: JSONObject, type: String) {
        guard type == "activity", let id = clean(record["id"] as? String, limit: 96),
              let value = record["phase"] as? String, let phase = Phase(rawValue: value),
              let at = timestamp(record["timestamp"]), at.timeIntervalSinceNow < 60 else { return }
        let stage = (record["stage"] as? String).flatMap(Stage.init(rawValue:))
        if let last = bridge[id], last.updated > at { return }
        let start = timestamp(record["started"]) ?? bridge[id]?.started ?? at
        bridge[id] = Activity(id: id, agent: .other, client: clean(record["agent"] as? String, limit: 32),
                              cwd: record["cwd"] as? String, title: record["title"] as? String,
                              phase: phase, stage: stage, started: min(start, at), updated: at)
        if bridge.count > 64, let oldest = bridge.min(by: { $0.value.updated < $1.value.updated }) {
            bridge.removeValue(forKey: oldest.key)
        }
    }
}
