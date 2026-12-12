import AppKit
import AgentIslandCore
import OSLog
import SwiftUI

@main
struct AgentIslandApp {
    @MainActor
    static func main() async {
        if CommandLine.arguments.contains("--diagnose") {
            let monitor = LocalMonitor()
            let watch = CommandLine.arguments.contains("--watch")
            repeat {
                let snapshot = await monitor.refresh()
                for (source, state) in snapshot.sources.sorted(by: { $0.key.rawValue < $1.key.rawValue }) {
                    let stages = snapshot.activities.filter { $0.agent == source }.map { activity in
                        activity.phase.rawValue + (activity.stage.map { "/" + $0.rawValue } ?? "")
                    }
                    print("\(source.rawValue): \(state.rawValue) [\(stages.joined(separator: ", "))]")
                }
                fflush(nil)
                if watch { try? await Task.sleep(for: .seconds(2)) }
            } while watch
            return
        }

        let app = NSApplication.shared
        let delegate = IslandController()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }
}

enum Presentation: String {
    case compact, preview, pinned
}

@MainActor
final class IslandModel: ObservableObject {
    @Published var snapshot = Snapshot()
    @Published var presentation = Presentation.compact
    @Published var showConnections = false
    @Published var notchWidth: CGFloat = 185
    @Published var notchHeight: CGFloat = 32
    @Published var hasNotch = true
    @Published var now = Date()
    @Published var focusedID: String?
    var toggle: () -> Void = {}
    var select: (String) -> Void = { _ in }
    var toggleSources: () -> Void = {}

    var headline: Activity? {
        snapshot.live.first ?? snapshot.recent.first {
            now.timeIntervalSince($0.updated) < 45 && $0.phase != .unconfirmed
        }
    }

    var focus: Activity? {
        if let focusedID, let selected = snapshot.activities.first(where: { $0.id == focusedID }) {
            return selected
        }
        return headline ?? (presentation == .pinned ? snapshot.activities.first : nil)
    }

    var remaining: [Activity] {
        let id = focus?.id
        return snapshot.activities.filter { $0.id != id }
    }

    var compactSide: CGFloat { snapshot.live.count > 1 ? 40 : 33 }

    var expandedWidth: CGFloat {
        max(IslandMetrics.pinnedWidth, notchWidth + 232)
    }

    func size(for mode: Presentation) -> CGSize {
        switch mode {
        case .compact:
            let ears = IslandMetrics.topRadius(.compact) * 2
            let width = hasNotch
                ? notchWidth + ears + (headline == nil ? 0 : compactSide * 2)
                : (headline == nil ? 110 : 196)
            return CGSize(width: width, height: notchHeight)
        case .preview, .pinned:
            let pinned = mode == .pinned
            let width = expandedWidth
            let bodyHeight: CGFloat
            if pinned && showConnections {
                bodyHeight = 19 + CGFloat(snapshot.sources.count) * IslandMetrics.sourceHeight
            } else if let focus {
                let hero = IslandMetrics.detailHeight(for: focus, width: width)
                let rows = pinned ? remaining.count : 0
                let list = rows == 0 ? 0 : min(5, rows) * IslandMetrics.rowHeight + 36
                bodyHeight = hero + CGFloat(list)
            } else {
                bodyHeight = 66
            }
            return CGSize(width: width, height: max(notchHeight, 34) + bodyHeight)
        }
    }

    var islandSize: CGSize { size(for: presentation) }

}

private final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class IslandController: NSObject, NSApplicationDelegate {
    private let model = IslandModel()
    private let monitor = LocalMonitor()
    private let logger = Logger(subsystem: "org.agentisland.AgentIsland", category: "island")
    private var panel: IslandPanel?
    private var statusItem: NSStatusItem?
    private var refreshTask: Task<Void, Never>?
    private var hover = HoverDwell()
    private var outsideClick: Any?
    private var localClick: Any?
    private var pointerTimer: Timer?
    private var hidden = false
    private var waitForPointerExit = false
    private var anchor = NSPoint.zero
    private var targetFrame = NSRect.zero
    private var compactArea = NSRect.zero

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.toggle = { [weak self] in self?.togglePanel() }
        model.select = { [weak self] id in
            self?.model.focusedID = id
            self?.place()
        }
        model.toggleSources = { [weak self] in
            self?.model.showConnections.toggle()
            self?.place()
        }
        let window = IslandPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        window.title = "Agent Island"
        window.identifier = NSUserInterfaceItemIdentifier("AgentIslandPanel")
        window.level = .statusBar
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        let host = NSHostingView(rootView: IslandView(model: model))
        host.sizingOptions = []
        window.contentView = host
        panel = window

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Agent Island")
        item.button?.toolTip = "Agent Island"
        let menu = NSMenu()
        menu.addItem(withTitle: "显示任务", action: #selector(showTasks), keyEquivalent: "")
        menu.addItem(withTitle: "显示或隐藏岛", action: #selector(toggleVisibility), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 Agent Island", action: #selector(quit), keyEquivalent: "q")
        for row in menu.items where !row.isSeparatorItem { row.target = self }
        item.menu = menu
        statusItem = item

        NotificationCenter.default.addObserver(self, selector: #selector(reposition),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reposition),
                                                          name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        outsideClick = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.handleMouseDown(at: NSEvent.mouseLocation)
            }
        }
        localClick = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            let handled = MainActor.assumeIsolated {
                guard let self, self.model.presentation != .pinned else { return false }
                return self.handleMouseDown(at: NSEvent.mouseLocation)
            }
            return handled ? nil : event
        }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.samplePointer() }
        }
        timer.tolerance = 0.008
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        reposition()
        refreshTask = Task { [weak self, monitor] in
            while !Task.isCancelled {
                let snapshot = await monitor.refresh()
                self?.update(snapshot)
                try? await Task.sleep(for: .seconds(1.5))
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showTasks()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        refreshTask?.cancel()
        pointerTimer?.invalidate()
        if let outsideClick { NSEvent.removeMonitor(outsideClick) }
        if let localClick { NSEvent.removeMonitor(localClick) }
    }

    private func update(_ snapshot: Snapshot) {
        model.now = Date()
        if model.snapshot != snapshot {
            model.snapshot = snapshot
            if let id = model.focusedID, !snapshot.activities.contains(where: { $0.id == id }) {
                model.focusedID = nil
            }
        }
        let count = snapshot.live.count
        statusItem?.button?.toolTip = count > 0 ? "Agent Island · \(count) 个任务进行中" : "Agent Island"
        place()
    }

    @objc private func reposition() {
        guard let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.screens.first else {
            panel?.orderOut(nil)
            return
        }
        let left = screen.auxiliaryTopLeftArea?.maxX ?? screen.frame.midX
        let right = screen.auxiliaryTopRightArea?.minX ?? screen.frame.midX
        let notchWidth = right - left
        let notched = screen.safeAreaInsets.top > 0 && notchWidth > 0
        // The island hangs from the very top edge of the screen and grows out of the notch.
        anchor = NSPoint(x: notched ? (left + right) / 2 : screen.frame.midX, y: screen.frame.maxY)
        model.hasNotch = notched
        model.notchWidth = notched ? notchWidth : 0
        let menuBar = screen.frame.maxY - screen.visibleFrame.maxY
        model.notchHeight = notched ? screen.safeAreaInsets.top : (menuBar > 0 ? menuBar : 24)
        place()
    }

    private func place() {
        guard let panel, anchor != .zero else { return }
        if hidden {
            panel.orderOut(nil)
            return
        }

        // The window is a fixed transparent canvas; SwiftUI animates the island inside it, so the
        // window never resizes mid-animation (that resizing was what made the island jitter).
        let canvas = NSSize(width: model.expandedWidth + IslandMetrics.canvasMargin * 2,
                            height: model.notchHeight + 436 + IslandMetrics.canvasMargin)
        let canvasFrame = NSRect(x: anchor.x - canvas.width / 2, y: anchor.y - canvas.height,
                                 width: canvas.width, height: canvas.height).integral
        if panel.frame != canvasFrame { panel.setFrame(canvasFrame, display: true) }

        let compact = model.size(for: .compact)
        compactArea = NSRect(x: anchor.x - compact.width / 2, y: anchor.y - compact.height,
                             width: compact.width, height: compact.height + 1)
        let size = model.islandSize
        let frame = NSRect(x: anchor.x - size.width / 2, y: anchor.y - size.height,
                           width: size.width, height: size.height + 1)
        if frame != targetFrame {
            targetFrame = frame
            logger.info("Island \(self.model.presentation.rawValue, privacy: .public) frame \(NSStringFromRect(frame), privacy: .public)")
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        updateHitTesting()
    }

    private func updateHitTesting() {
        guard let panel else { return }
        let ignores = !targetFrame.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }

    /// Any click on the island while it is compact or previewing opens the full list immediately.
    private func handleMouseDown(at point: NSPoint) -> Bool {
        guard !hidden else { return false }
        let inside = targetFrame.contains(point) || compactArea.contains(point)
        if model.presentation == .pinned {
            if !inside { dismiss() }
            return false
        }
        guard inside else { return false }
        setPresentation(.pinned)
        return true
    }

    private func samplePointer() {
        guard !hidden else { return }
        updateHitTesting()
        guard NSEvent.pressedMouseButtons == 0 else {
            hover.reset()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        trackHover(at: NSEvent.mouseLocation, now: now)
    }

    private func trackHover(at point: NSPoint, now: TimeInterval) {
        guard model.presentation != .pinned else { return }
        let atTrigger = compactArea.contains(point)
        if waitForPointerExit && !atTrigger { waitForPointerExit = false }
        let previewing = model.presentation == .preview
        let inside = previewing
            ? targetFrame.insetBy(dx: -5, dy: -5).contains(point)
            : atTrigger && !waitForPointerExit
        if let change = hover.change(previewing: previewing, pointerInside: inside, now: now) {
            setPresentation(change ? .preview : .compact)
        }
    }

    private func setPresentation(_ presentation: Presentation) {
        hover.reset()
        if presentation != .pinned { model.showConnections = false }
        if presentation == .compact {
            model.focusedID = nil
        } else if model.presentation == .compact {
            model.focusedID = model.headline?.id
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            model.presentation = presentation
        } else {
            withAnimation(IslandMetrics.spring(expanding: presentation != .compact)) { model.presentation = presentation }
        }
        place()
    }

    private func togglePanel() {
        if model.presentation == .pinned { dismiss() } else { setPresentation(.pinned) }
    }

    private func dismiss() {
        waitForPointerExit = compactArea.contains(NSEvent.mouseLocation)
        setPresentation(.compact)
    }

    @objc private func showTasks() {
        hidden = false
        setPresentation(.pinned)
    }

    @objc private func toggleVisibility() {
        hidden.toggle()
        dismiss()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
