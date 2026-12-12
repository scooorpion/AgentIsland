import AgentIslandCore
import AppKit
import SwiftUI

@MainActor
enum IslandMetrics {
    static let pinnedWidth: CGFloat = 412
    static let canvasMargin: CGFloat = 32
    static let sourceHeight: CGFloat = 45
    static let rowHeight = 52
    static let inset: CGFloat = 19
    static let titleFont = NSFont.systemFont(ofSize: 16, weight: .semibold)

    static func topRadius(_ mode: Presentation) -> CGFloat { mode == .compact ? 6 : 12 }
    static func bottomRadius(_ mode: Presentation) -> CGFloat { mode == .compact ? 10 : 26 }

    static func detailHeight(for item: Activity, width: CGFloat) -> CGFloat {
        let available = width - 2 * (inset + topRadius(.pinned))
        let titleWidth = (item.subject as NSString).size(withAttributes: [.font: titleFont]).width
        let extraLine: CGFloat = ceil(titleWidth) > available - 2 ? 21 : 0
        let planHeight: CGFloat = item.activePlan.map { $0.current == nil ? 25 : 45 } ?? 0
        return 68 + extraLine + planHeight
    }

    static func spring(expanding: Bool) -> Animation {
        expanding ? .spring(response: 0.34, dampingFraction: 0.81)
                  : .spring(response: 0.27, dampingFraction: 0.94)
    }
}

private enum Ink {
    static let text = Color.white.opacity(0.97)
    static let muted = Color(white: 0.65)
    static let quiet = Color(white: 0.55)
    static let active = Color(red: 0.435, green: 0.922, blue: 0.82)
    static let divider = Color.white.opacity(0.13)
}

private extension Phase {
    var tint: Color {
        switch self {
        case .running: Ink.active
        case .waiting: Color(red: 1, green: 0.76, blue: 0.38)
        case .failed: Color(red: 1, green: 0.52, blue: 0.49)
        case .completed: Color(red: 0.66, green: 0.86, blue: 0.62)
        case .stopped, .unconfirmed: Ink.muted
        }
    }
}

private extension Activity {
    var appName: String {
        switch agent {
        case .claude: "Claude"
        case .other: client ?? "Agent"
        default: agent.rawValue
        }
    }

    var status: String {
        if phase == .waiting { return "等待回复" }
        return phase == .running ? stage?.label ?? phase.label : phase.label
    }

    var activePlan: Plan? {
        guard phase.isLive, let plan, plan.total > 0 else { return nil }
        return plan
    }

    var metadata: String {
        [agent == .other ? nil : client, project == subject ? nil : project]
            .compactMap { $0 }.joined(separator: " · ")
    }

    func time(at now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(phase.isLive ? started : updated)))
        if !phase.isLive {
            if seconds < 60 { return "刚刚" }
            if seconds < 3600 { return "\(seconds / 60) 分钟前" }
            return "\(seconds / 3600) 小时前"
        }
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct IslandView: View {
    @ObservedObject var model: IslandModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mode = model.presentation
        let size = model.islandSize
        let shape = IslandShape(topRadius: IslandMetrics.topRadius(mode),
                                bottomRadius: IslandMetrics.bottomRadius(mode))
        ZStack(alignment: .top) {
            shape.fill(.black)
                .shadow(color: .black.opacity(mode == .compact ? 0 : 0.32),
                        radius: mode == .compact ? 0 : 14, y: mode == .compact ? 0 : 7)
                .accessibilityHidden(true)
            ZStack(alignment: .top) {
                if mode == .compact {
                    compact
                        .frame(width: size.width - 2 * IslandMetrics.topRadius(mode), height: size.height)
                        .transition(.opacity)
                } else {
                    expandedContent
                        .frame(width: size.width - 2 * IslandMetrics.topRadius(mode), height: size.height, alignment: .top)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(reduceMotion ? nil : IslandMetrics.spring(expanding: mode != .compact), value: size)
        .foregroundStyle(Ink.text)
        .preferredColorScheme(.dark)
    }

    private var compact: some View {
        Button(action: model.toggle) {
            HStack(spacing: 0) {
                if let item = model.headline {
                    AppMark(agent: item.agent, size: 22)
                        .frame(width: model.compactSide)
                    if !model.hasNotch {
                        Text(item.appName).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.status).font(.system(size: 11, weight: .medium))
                            .foregroundStyle(item.phase.tint).lineLimit(1)
                    } else {
                        Spacer(minLength: model.notchWidth)
                    }
                    HStack(spacing: 4) {
                        Signal(phase: item.phase)
                        if model.snapshot.live.count > 1 {
                            Text("\(model.snapshot.live.count)")
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(item.phase.tint)
                        }
                    }
                    .frame(width: model.compactSide)
                } else if !model.hasNotch {
                    Text("Agent Island").font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.muted)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.headline.map { "\($0.appName)，\($0.status)" } ?? "Agent Island，空闲")
        .accessibilityHint("点击固定任务列表")
    }

    @ViewBuilder private var expandedContent: some View {
        if model.presentation == .preview {
            Button(action: model.toggle) { expanded }
                .buttonStyle(.plain)
                .accessibilityHint("点击固定任务列表")
        } else {
            expanded
        }
    }

    private var expanded: some View {
        VStack(spacing: 0) {
            header
            if model.showConnections {
                connections
            } else if let item = model.focus {
                detail(item)
                    .id(item.id)
                    .transition(.opacity)
                if model.presentation == .pinned && !model.remaining.isEmpty {
                    otherTasks
                }
            } else {
                empty
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: model.focusedID)
    }

    private var header: some View {
        let pinned = model.presentation == .pinned
        let item = model.focus
        return HStack(spacing: 0) {
            HStack(spacing: 5) {
                if model.showConnections {
                    SmallButton(icon: "chevron.left", label: "返回任务", action: model.toggleSources)
                    Text("来源")
                } else if let item {
                    AppMark(agent: item.agent, size: 23)
                    Text(item.appName)
                } else {
                    Image(systemName: "waveform").foregroundStyle(Ink.muted)
                    Text("空闲")
                }
            }
            .font(.system(size: 11.5, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, alignment: .leading)
            Color.clear.frame(width: model.notchWidth + 4).accessibilityHidden(true)
            HStack(spacing: 6) {
                if pinned {
                    if !model.showConnections {
                        SmallButton(icon: "info.circle", label: "查看数据来源", action: model.toggleSources)
                    }
                    SmallButton(icon: "chevron.up", label: "收起任务", action: model.toggle)
                } else if let item {
                    Signal(phase: item.phase)
                    ActivityTime(item: item)
                        .font(.system(size: 11, weight: .medium, design: .rounded).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(item.phase.isLive ? item.phase.tint : Ink.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 13)
        .frame(height: max(model.notchHeight, 34))
    }

    private func detail(_ item: Activity) -> some View {
        let pinned = model.presentation == .pinned
        let width = model.islandSize.width
        return VStack(alignment: .leading, spacing: 0) {
            Text(item.subject)
                .font(Font(IslandMetrics.titleFont))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(item.subject)
            HStack(spacing: 7) {
                if pinned { Signal(phase: item.phase) }
                Text(item.status)
                    .fontWeight(.medium)
                    .foregroundStyle(item.phase.tint)
                    .fixedSize()
                if !item.metadata.isEmpty {
                    Circle().fill(Ink.quiet.opacity(0.7)).frame(width: 3, height: 3)
                    Text(item.metadata).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if pinned {
                    ActivityTime(item: item).monospacedDigit().fixedSize()
                } else {
                    HStack(spacing: 3) {
                        if model.snapshot.live.count > 1 { Text("\(model.snapshot.live.count) 个进行中") }
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                    }
                    .fixedSize()
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Ink.muted)
            .padding(.top, 8)
            if let plan = item.activePlan {
                PlanStrip(plan: plan, tint: item.phase.tint).padding(.top, 10)
            }
        }
        .padding(.horizontal, IslandMetrics.inset)
        .padding(.top, 9)
        .frame(height: IslandMetrics.detailHeight(for: item, width: width), alignment: .top)
        .accessibilityElement(children: .combine)
    }

    private var otherTasks: some View {
        let items = model.remaining
        return VStack(spacing: 0) {
            Rectangle().fill(Ink.divider).frame(height: 1).padding(.horizontal, IslandMetrics.inset)
            HStack {
                Text(items.allSatisfy { !$0.phase.isLive } ? "最近任务" : "其他任务")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Ink.quiet)
                Spacer()
            }
            .padding(.horizontal, IslandMetrics.inset)
            .frame(height: 26, alignment: .bottom)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        TaskRow(item: item) { model.select(item.id) }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(5, items.count) * IslandMetrics.rowHeight))
        }
    }

    private var empty: some View {
        VStack(spacing: 5) {
            Text("暂无运行中的任务").font(.system(size: 14, weight: .semibold))
            if !model.snapshot.recent.isEmpty {
                Text("点击查看最近任务").font(.system(size: 11)).foregroundStyle(Ink.muted)
            }
        }
        .frame(height: 52)
    }

    private var connections: some View {
        VStack(spacing: 0) {
            ForEach(Agent.allCases.filter { model.snapshot.sources[$0] != nil }, id: \.self) { agent in
                let state = model.snapshot.sources[agent] ?? .missing
                HStack(spacing: 9) {
                    AppMark(agent: agent, size: 25)
                    Text(agent.rawValue).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Circle().fill(state == .connected ? Ink.active : Phase.waiting.tint).frame(width: 6, height: 6)
                    Text(state.label).foregroundStyle(Ink.muted).font(.system(size: 11.5))
                }
                .frame(height: IslandMetrics.sourceHeight)
            }
        }
        .padding(.top, 4)
        .padding(.horizontal, IslandMetrics.inset)
    }
}

private struct ActivityTime: View {
    let item: Activity

    var body: some View {
        TimelineView(.periodic(from: item.phase.isLive ? item.started : item.updated,
                               by: item.phase.isLive ? 1 : 60)) { context in
            Text(item.time(at: context.date))
        }
    }
}

private struct TaskRow: View {
    let item: Activity
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                AppMark(agent: item.agent, size: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.subject).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                    Text([item.appName, item.metadata].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.system(size: 11)).foregroundStyle(Ink.quiet).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 4) {
                        if item.phase != .running {
                            Image(systemName: item.phase.icon).font(.system(size: 9, weight: .semibold))
                        }
                        Text(item.status)
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(item.phase == .completed ? Ink.muted : item.phase.tint)
                    ActivityTime(item: item).font(.system(size: 10.5).monospacedDigit()).foregroundStyle(Ink.quiet)
                }
                .fixedSize()
            }
            .padding(.horizontal, 9)
            .frame(height: CGFloat(IslandMetrics.rowHeight) - 4)
            .background(Color.white.opacity(hovered ? 0.095 : 0), in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: hovered)
        .accessibilityHint("在上方查看任务详情")
    }
}

private struct SmallButton: View {
    let icon: String
    let label: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 25, height: 25)
                .foregroundStyle(hovered ? Ink.text : Ink.muted)
                .background(.white.opacity(hovered ? 0.17 : 0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityLabel(label)
        .help(label)
    }
}

private struct AppMark: View {
    let agent: Agent
    let size: CGFloat

    private static let icons: [Agent: NSImage] = {
        let identifiers: [Agent: String] = [
            .codex: "com.openai.codex", .claude: "com.anthropic.claudefordesktop",
            .openCode: "ai.opencode.desktop"
        ]
        return identifiers.compactMapValues { identifier in
            guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return nil }
            return NSWorkspace.shared.icon(forFile: app.path)
        }
    }()

    var body: some View {
        Group {
            if let icon = Self.icons[agent] {
                Image(nsImage: icon).resizable().interpolation(.high)
            } else {
                Image(systemName: agent.icon).resizable().scaledToFit().padding(3)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

private struct Signal: View {
    let phase: Phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if phase == .running {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { context in
                    let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
                    Canvas { canvas, size in
                        for index in 0..<5 {
                            let amplitude = 1 - 0.28 * abs(Double(index) - 2)
                            let wave = sin(time * 5.2 + Double(index) * 1.27)
                            let height = 3 + (7.5 + wave * 4.5) * amplitude
                            let bar = CGRect(x: Double(index) * 3.6, y: (size.height - height) / 2,
                                             width: 2.2, height: height)
                            canvas.fill(Path(roundedRect: bar, cornerRadius: 1.1), with: .color(Ink.active))
                        }
                    }
                }
                .frame(width: 17, height: 15)
            } else {
                Image(systemName: phase.icon)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(phase.tint)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PlanStrip: View {
    let plan: Plan
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 9) {
                GeometryReader { geometry in
                    let count = min(40, max(1, plan.total))
                    let gap: CGFloat = 3
                    let width = (geometry.size.width - CGFloat(count - 1) * gap) / CGFloat(count)
                    let fraction = CGFloat(plan.done) / CGFloat(plan.total)
                    HStack(spacing: gap) {
                        ForEach(0..<count, id: \.self) { index in
                            let filled = min(1, max(0, fraction * CGFloat(count) - CGFloat(index)))
                            Capsule().fill(.white.opacity(0.18))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(tint).frame(width: max(0, width * filled))
                                }
                        }
                    }
                }
                .frame(height: 4)
                Text("\(plan.done)/\(plan.total)").font(.system(size: 11).monospacedDigit()).foregroundStyle(Ink.muted)
            }
            if let current = plan.current {
                Text(current).font(.system(size: 11.5)).foregroundStyle(Ink.muted).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("计划完成 \(plan.done) 项，共 \(plan.total) 项")
    }
}
