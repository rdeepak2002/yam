import AppKit
import Combine

struct WorkspaceSnapshot: Decodable {
    var closing: [String: String]?
    let active: String
    let spaces: [Space]
    var space: Space { spaces.first { $0.id == active } ?? spaces[0] }
    var tab: Tab { space.selected }
    var pane: Node { tab.selected }
    var project: ProjectKey {
        ProjectKey(pane, directory: pane.type == "selector" ? nil : space.directories?[pane.machine])
    }
    var panes: [Node] { spaces.flatMap { $0.tabs.flatMap { $0.root.leaves } } }
    var attention: [Node] { panes.filter { !$0.message.isEmpty } }
}

struct Space: Decodable, Identifiable {
    let id, name, active: String
    let theme_slot: Int?
    let tabs: [Tab]
    let directories: [String: String]?
    let comments: [ReviewComment]?
    var selected: Tab { tabs.first { $0.id == active } ?? tabs[0] }
}

struct Tab: Decodable, Identifiable {
    let id, name, active: String
    let root: Node
    var selected: Node { root.leaves.first { $0.id == active } ?? root.leaves[0] }
    var symbol: String {
        root.children == nil ? root.symbol : root.down == true ? "rectangle.split.1x2" : "rectangle.split.2x1"
    }
    var display: String {
        if !name.isEmpty { return name }
        if root.children == nil { return root.display }
        let labels = root.leaves.map { pane in
            if !pane.label.isEmpty { return pane.label }
            return pane.appSource?.application ?? (pane.type == "command" ? "Terminal" : pane.display)
        }
        var seen = Set<String>()
        return labels.filter { seen.insert($0).inserted }.map { label in
            let count = labels.filter { $0 == label }.count
            return count == 1 ? label : "\(label) × \(count)"
        }.joined(separator: " · ")
    }
}

/// Retain SwiftUI observation at one divider. A geometry event must not
/// invalidate tabs, editor models, terminal subscriptions or the sidebar.
@Observable final class SplitRatio: Decodable {
    var value: Double
    init(from decoder: Decoder) throws {
        value = try decoder.singleValueContainer().decode(Double.self)
    }
}

struct Node: Decodable, Identifiable {
    struct Launch: Decodable {
        let application: String
        let file, url: String?
        let pid: pid_t?
        let windowTitle: String?
        let windowID: CGWindowID?
        let new: Bool?
        var targeted: Bool { pid != nil || windowTitle != nil || windowID != nil }

        enum CodingKeys: String, CodingKey {
            case application, file, url, pid, new
            case windowTitle = "window_title"
            case windowID = "window_id"
        }
    }
    let launch: Launch?
    let id: String
    let children: [Node]?
    let down: Bool?
    let ratio: SplitRatio?
    let via: String?
    private let kind, host, cwd, name, title, alert, value: String?

    func divider(_ target: String) -> SplitRatio? {
        if id == target { return ratio }
        for child in children ?? [] {
            if let found = child.divider(target) { return found }
        }
        return nil
    }

    var leaves: [Node] { children?.flatMap(\.leaves) ?? [self] }
    var type: String { kind ?? "shell" }
    var machine: String { host ?? "local" }
    var directory: String { cwd ?? "~" }
    var label: String { name ?? "" }
    var message: String { alert ?? "" }
    var source: String { value ?? "" }
    var appSource: WindowSource? { type == "window" ? WindowSource.decode(source) : nil }
    var isTerminal: Bool { ["shell", "codex", "claude", "pi", "command", "tool"].contains(type) }
    var display: String {
        if !label.isEmpty { return label }
        if let title, !title.isEmpty, title != "localhost", title != ProcessInfo.processInfo.hostName, !title.hasSuffix(".local") {
            return title
        }
        switch type {
        case "selector": return "New Panel"
        case "shell": return "Terminal"
        case "editor": return ((source.isEmpty ? directory : source) as NSString).lastPathComponent
        case "review":
            let project = (directory as NSString).lastPathComponent
            return "Changes · \(project) · \(machine == "local" ? "Local" : machine)"
        case "window": return appSource?.display ?? "Application"
        default: return type.capitalized
        }
    }
    var symbol: String {
        switch type {
        case "selector": "square.grid.2x2"
        case "codex": "hexagon"
        case "claude": "sun.max"
        case "pi": "pi"
        case "browser": "globe"
        case "window": "macwindow"
        case "editor": "doc.text"
        case "tool": "pencil.and.outline"
        case "review": "arrow.triangle.branch"
        default: "terminal"
        }
    }
}

enum Paths {
    static let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/yam")
    static let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["YAM_HOME"]
        ?? NSHomeDirectory() + "/.yam", isDirectory: true)
}

struct Connection: Decodable {
    let id, phase: String
    let delay: Int
    var started = Date()
    enum CodingKeys: String, CodingKey { case id, phase, delay }
}

@MainActor
final class Workspace: ObservableObject {
    weak var window: NSWindow?
    private var saveLayoutTask: Task<Void, Never>?

    init() {
        if let layout = settings.layout {
            sidebar = layout.sidebar == nil ? nil : "Spaces"
            sidebarWidth = min(440, max(160, layout.width))
            agentListHeight = layout.agentListHeight
            collapsed = layout.collapsed
            zoom = layout.zoom
        }
    }

    func scheduleLayoutSave() {
        guard state != nil, !stopping else { return }
        saveLayoutTask?.cancel()
        saveLayoutTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(220)) } catch { return }
            self?.saveLayout()
        }
    }

    private func saveLayout() {
        guard state != nil, let window else { return }
        let frame = window.styleMask.contains(.fullScreen) ? settings.layout?.frame ?? "" : window.frameDescriptor
        let layout = WorkspaceLayout(frame: frame, sidebar: sidebar, width: sidebarWidth,
                                     agentListHeight: agentListHeight, collapsed: collapsed, zoom: zoom)
        if layout != settings.layout { settings.layout = layout }
    }

    private var interactingWith: pid_t?
    private(set) weak var directView: EmbeddedWindow?

    // Let a fitted Blender viewport present its own Metal frames. It stays
    // managed by the pane with the same placement, tab and detach lifecycle.
    func interactInPlace(_ view: EmbeddedWindow, source: WindowSource) {
        guard let window, originalView == nil, view.window === window, view.canPresentInPlace(source) else { return }
        directView = view
        interactingWith = source.pid
        updateOrder()
    }

    private(set) weak var originalView: EmbeddedWindow?

    // Cover a native source only while the workspace, or the app explicitly
    // focused through the pane, is active. One owner avoids overlapping timers
    // restoring different window levels when the user switches panes quickly.
    func cover(_ pid: pid_t? = nil) {
        directView = nil
        let previous = originalView
        originalView = nil
        previous?.resumeFit()
        interactingWith = pid
        updateOrder()
    }

    func revealOriginal(_ view: EmbeddedWindow) {
        directView = nil
        originalView = view
        interactingWith = nil
        updateOrder()
    }

    func updateOrder() {
        guard let window else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front != getpid(), front != interactingWith { interactingWith = nil }
        let native = views.values.contains { ($0 as? EmbeddedWindow)?.hasFocus(front) == true }
        let focused = front == getpid() || native || (interactingWith != nil && front == interactingWith)
        let visible = !NSApp.isHidden && !window.isMiniaturized && !window.styleMask.contains(.fullScreen)
        let embedded = views.values.contains { $0 is EmbeddedWindow && $0.window === window }
        if !visible || !focused || directView?.window !== window { directView = nil }
        // Mission Control selects and orders normal windows. Do not change
        // levels on the way into YAM, or leave a raised workspace floating
        // above an unrelated app. Only a keyboard handoff needs a cover.
        let protect = front != getpid() && interactingWith != nil && directView == nil &&
            originalView == nil && embedded && focused && visible
        let target = protect ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1) : .normal
        if window.level != target { window.level = target }
    }

    // A background launch can finish after the user has switched apps.
    // Keep the workspace above the new source without raising either to
    // the front or activating a window on a different desktop.
    func keepSourceBehind(_ source: WindowSource, sheet: CGWindowID? = nil) {
        guard directView == nil else { return }
        let top = sheet ?? source.window
        guard let window, originalView == nil, !NSApp.isHidden, !window.isMiniaturized, window.isVisible,
              window.isOnActiveSpace, window.level == .normal, !window.styleMask.contains(.fullScreen),
              let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                    CGWindowID(window.windowNumber)) as? [[String: Any]],
              list.contains(where: { $0[kCGWindowNumber as String] as? CGWindowID == top
                  && $0[kCGWindowOwnerPID as String] as? pid_t == source.pid }) else { return }
        window.order(.above, relativeTo: Int(top))
    }

    func constrain(to required: CGSize) {
        guard let window, let screen = window.screen else { return }
        let bounds = screen.visibleFrame
        let minimum = CGSize(width: min(bounds.width, max(800, required.width)),
                             height: min(bounds.height, max(460, required.height)))
        if window.minSize != minimum { window.minSize = minimum }
        guard !window.styleMask.contains(.fullScreen), !window.inLiveResize else { return }
        var frame = window.frame
        guard frame.width < minimum.width || frame.height < minimum.height else { return }
        frame.size.width = max(frame.width, minimum.width)
        frame.size.height = max(frame.height, minimum.height)
        frame.origin.x = max(bounds.minX, min(frame.minX, bounds.maxX - frame.width))
        frame.origin.y = max(bounds.minY, min(frame.minY, bounds.maxY - frame.height))
        window.setFrame(frame, display: true)
    }

    let themeRunner = ThemeRunner()
    @Published var agents = [String: String]() {
        didSet {
            guard oldValue != agents else { return }
            agentTasks = agentTasks.filter { agents[$0.key] == oldValue[$0.key] }
            if agents.isEmpty {
                agentSampler?.cancel()
                agentSampler = nil
            } else if agentSampler == nil {
                agentSampler = Task { [weak self] in
                    while !Task.isCancelled {
                        guard self != nil else { return }
                        self?.sampleAgents()
                        do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                    }
                }
            }
            themeRunner.refresh(self)
        }
    }
    private var agentSampler: Task<Void, Never>?
    @Published private(set) var agentTasks = [String: String]()

    private func sampleAgents() {
        // The phone still needs current agent activity when another app
        // covers the Mac window. Skip animation ticks while it is hidden.
        // Include hidden tabs without activating them. Only category names
        // reach the theme process, never the contents of a terminal.
        var next = [String: String]()
        for id in agents.keys {
            if let text = (views[id] as? TerminalView)?.visibleText(live: true) {
                next[id] = AgentActivity.category(text)
            }
        }
        if next != agentTasks { agentTasks = next }
        if !themeRunner.suspended { themeRunner.advance(self) }
    }
    @Published var settingsOpen = false
    let mobile = MobileSharing()
    enum Section: String, CaseIterable {
        case general = "General"
        case panels = "Panels"
        case appearance = "Appearance"
        case machines = "Machines"
        case notifications = "Notifications"
        case agentLaunch = "Agents"
        case permissions = "Permissions"
        case shortcuts = "Shortcuts"
        case mobile = "Mobile"
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .panels: "rectangle.split.2x1"
            case .appearance: "paintpalette"
            case .machines: "desktopcomputer"
            case .notifications: "bell"
            case .agentLaunch: "sparkles"
            case .permissions: "hand.raised"
            case .shortcuts: "keyboard"
            case .mobile: "iphone"
            }
        }
    }
    func showSettings(_ page: Section) {
        settingsSection = page
        settingsOpen = true
    }
    @Published var openingReview: ProjectKey?
    @Published var reviewRefresh = 0
    @Published var settingsSection: Section = .general

    func applyAppearance() {
        let theme = settings.theme ?? Theme()
        NSApp.appearance = theme.resolvedAppearance.native
        applyPalette()
        themeRunner.refresh(self)
    }

    func configureNotices() {
        PanelNotices.shared.select = { [weak self] id in
            guard let self, state?.attention.contains(where: { $0.id == id }) == true else { return }
            NSApp.activate()
            window?.makeKeyAndOrderFront(nil)
            focus(id)
        }
        PanelNotices.shared.configure(settings.notifications != false && settings.systemNotifications == true) { [weak self] in
            self?.settings.systemNotifications = false
            self?.error = "Allow YAM notifications in System Settings → Notifications."
        }
    }

    func applyPalette() {
        ThemeStore.shared.apply(settings.theme ?? Theme(), to: self)
    }

    @Published var settings = Settings.load() {
        didSet {
            if oldValue.agentPanelAccess != settings.agentPanelAccess { panelTools.reset() }
            do { try settings.save() } catch { self.error = error.localizedDescription }
            if oldValue.theme != settings.theme { applyAppearance() }
            if oldValue.systemNotifications != settings.systemNotifications || oldValue.notifications != settings.notifications {
                configureNotices()
            }
            if oldValue.notifications != settings.notifications {
                banner = nil
                updateBadge()
            }
            if oldValue.fitApps != settings.fitApps {
                if !settings.fitApps { minimums.removeAll() }
                for case let view as EmbeddedWindow in views.values { view.fit() }
            }
        }
    }
    @Published var connections = [String: Connection]()
    @Published var minimums = [String: CGSize]()
    @Published var state: WorkspaceSnapshot?
    @Published var error: String?
    @Published var sidebar: String? = "Spaces" { didSet { scheduleLayoutSave() } }
    @Published var agentListHeight: CGFloat? { didSet { scheduleLayoutSave() } }
    @Published var sidebarWidth: CGFloat = 222 { didSet { scheduleLayoutSave() } }
    @Published var collapsed = Set<String>() { didSet { scheduleLayoutSave() } }
    @Published var zoom: String? { didSet { scheduleLayoutSave() } }
    @Published var installedAgents = ["local": AgentDiscovery.local()]
    let windowDrop = WindowDrop()
    @Published var editorShortcuts = false
    @Published var selectorChoices = [String: PanelOption]()
    var chooserTarget: String?
    @Published var chooser: String? { didSet { if chooser == nil { chooserTarget = nil } } }
    @Published var modifier: NSEvent.ModifierFlags = []
    @Published var searching = false
    @Published var banner: Node?
    private var dismissBanner: Task<Void, Never>?
    private var alertSound: NSSound?
    var showTreeForFile: (String, String, String)?
    @Published var projectSearch: SearchMode?
    var views: [String: NSView] = [:]
    let panelTools = AgentPanelTools()
    var pendingNativeLaunches = 0
    private(set) var editors: [String: EditorModel] = [:]
    func editor(for pane: Node) -> EditorModel? {
        guard pane.type == "editor" else { return nil }
        if let existing = editors[pane.id] { return existing }
        let model = EditorModel(pane, workspace: self)
        editors[pane.id] = model
        return model
    }
    var languageWorkers = [LanguageKey: ProjectService]()
    var codeHistory = [String: CodeHistory]()
    func forgetDocument(in pane: String) {
        if jumps[pane] != nil { jumps.removeValue(forKey: pane) }
        if settings.selections?[pane] != nil { settings.selections?[pane] = nil }
        for space in codeHistory.keys { codeHistory[space]?.forgetDocument(in: pane) }
    }
    var trustedProjects = Set<ProjectFolder>()
    @Published var jumps: [String: SourceLocation] = [:]
    var pendingJump: (host: String, directory: String, path: String, point: SourceLocation)?

    func source(for node: Node) -> WindowSource? {
        node.appSource ?? settings.browsers?[node.id]?.source
    }

    func record(_ lease: SourceLease, for id: String) {
        guard settings.leases?[id] != lease else { return }
        var records = settings.leases ?? [:]
        records[id] = lease
        settings.leases = records
    }

    func forEachVisibleWindow(_ action: (EmbeddedWindow) -> Void) {
        for case let view as EmbeddedWindow in views.values where view.window != nil { action(view) }
    }

    func parkWindows(_ parked: Bool) {
        for case let view as EmbeddedWindow in views.values { view.setParked(parked) }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var stopping = false
    private struct Event: Decodable {
        let panelRequest: AgentPanelRequest?
        struct Agent: Decodable { let id, name: String }
        struct Mouse: Decodable { let id: String; let captured: Bool }
        struct Resize: Decodable { let id: String; let ratio: Double }
        let resize: Resize?
        let mouse: Mouse?
        let agent: Agent?
        let state: WorkspaceSnapshot?
        let error: String?
        let connection: Connection?
        let closed: String?
        let detached: String?
    }

    func start() {
        #if canImport(Sparkle)
        if Updates.available { Updates.controller.startUpdater() }
        #endif
        process.executableURL = Paths.executable
        process.arguments = ["serve"]
        process.standardInput = input
        process.standardOutput = output
        let errors = Pipe()
        process.standardError = errors
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        do { try process.run() }
        catch { self.error = error.localizedDescription; return }
        // Drain continuously. Waiting for termination before reading can deadlock
        // when repeated I/O failures fill the service's stderr pipe.
        DispatchQueue.global(qos: .utility).async { [weak self, process] in
            var tail = Data()
            while true {
                let chunk = errors.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                tail.append(chunk)
                if tail.count > 8192 { tail = tail.suffix(8192) }
            }
            process.waitUntilExit()
            let message = String(decoding: tail, as: UTF8.self)
            Task { @MainActor in
                guard let self, !self.stopping else { return }
                self.error = message.isEmpty ? "Workspace service stopped (\(process.terminationStatus))" : message
            }
        }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let index = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: index)
            buffer.removeSubrange(...index)
            do {
                let event = try JSONDecoder().decode(Event.self, from: line)
                if let request = event.panelRequest {
                    Task { await panelTools.respond(to: request, in: self) }
                }
                if let error = event.error { self.error = error }
                if let closed = event.closed { state?.closing?.removeValue(forKey: closed) }
                if let connection = event.connection {
                    connections[connection.id] = connection
                    if connection.phase != "ready" && connection.phase != "controls" {
                        agents.removeValue(forKey: connection.id)
                    } else if connection.phase == "ready" {
                        if state?.panes.first(where: { $0.id == connection.id })?.message == TerminalView.exitMessage {
                            send(["--from", connection.id, "clear", "--if-message", TerminalView.exitMessage])
                        }
                        if state?.pane.id == connection.id { reconcileTerminalFocus() }
                    }
                }
                if let change = event.resize, let state {
                    for tab in state.spaces.lazy.flatMap(\.tabs) {
                        if let divider = tab.root.divider(change.id) {
                            divider.value = change.ratio
                            break
                        }
                    }
                }
                if let mouse = event.mouse {
                    (views[mouse.id] as? TerminalView)?.programCapturesMouse = mouse.captured
                }
                if let agent = event.agent {
                    agents[agent.id] = agent.name.isEmpty ? nil : agent.name
                    if !agent.name.isEmpty, let node = state?.panes.first(where: { $0.id == agent.id }) {
                        (views[agent.id] as? TerminalView)?.promoteCaption(node.display)
                    }
                }
                if let next = event.state { update(next, detached: event.detached) }
            } catch { self.error = error.localizedDescription }
        }
    }

    // This intent is consumed once, after the new view is mounted. A
    // restored pane or an explicit agent preview keeps focus on the page.
    private(set) var newBrowser: String?

    func takeAddressFocus(_ id: String) -> Bool {
        guard id == newBrowser, state?.pane.id == id else { return false }
        newBrowser = nil
        return true
    }

    private func update(_ next: WorkspaceSnapshot, detached: String?) {
        let initialLoad = state == nil
        let changed = state?.pane.id != next.pane.id
        if changed { newBrowser = nil }
        if !initialLoad, next.pane.type == "browser", next.pane.via == nil,
           state?.panes.contains(where: { $0.id == next.pane.id && $0.type == "browser" }) == false,
           next.pane.source == (settings.browserURL ?? (settings.availableBrowser == .chrome ? "" : "https://www.google.com/")) {
            newBrowser = next.pane.id
        }
        if changed, let id = state?.pane.id, let editor = editors[id] {
            editor.wantsTree = false
            editor.treeKeys.removeAll()
        }
        if let zoom, zoom != next.pane.id || next.tab.root.children == nil { self.zoom = nil }
        let panes = next.panes
        let ids = Set(panes.map(\.id))
        let spaces = Set(next.spaces.map(\.id))
        if !collapsed.isSubset(of: spaces) { collapsed.formIntersection(spaces) }
        let browsers = Set(panes.filter { $0.type == "browser" }.map(\.id))
        if Set(settings.browsers?.keys.map { $0 } ?? []) != browsers {
            var choices = (settings.browsers ?? [:]).filter { browsers.contains($0.key) }
            for id in browsers where choices[id] == nil {
                choices[id] = BrowserChoice(engine: settings.availableBrowser)
            }
            settings.browsers = choices
        }
        if settings.fitApps && settings.access.windows {
            // Chrome refuses widths below 500 pt on the current test machine.
            // Reserve that width before the first native frame arrives.
            for pane in panes where minimums[pane.id] != CGSize(width: 500, height: 0)
                && (settings.browserEngine(pane.id) == .chrome || pane.appSource?.bundle == Permission.chromeID) {
                minimums[pane.id] = CGSize(width: 500, height: 0)
            }
        }
        if minimums.keys.contains(where: { !ids.contains($0) }) {
            minimums = minimums.filter { ids.contains($0.key) }
        }
        if settings.overrides.keys.contains(where: { !ids.contains($0) }) {
            settings.overrides = settings.overrides.filter { ids.contains($0.key) }
        }
        if let selections = settings.selections, selections.keys.contains(where: { !ids.contains($0) }) {
            settings.selections = selections.filter { ids.contains($0.key) }
        }
        if let reviews = settings.reviews, reviews.keys.contains(where: { !ids.contains($0) }) {
            settings.reviews = reviews.filter { ids.contains($0.key) }
        }
        if let idsWithTrees = settings.fileTrees, idsWithTrees.keys.contains(where: { !ids.contains($0) }) {
            settings.fileTrees = idsWithTrees.filter { ids.contains($0.key) }
        }
        if connections.keys.contains(where: { !ids.contains($0) }) {
            connections = connections.filter { ids.contains($0.key) }
        }
        if initialLoad { mobile.restore(workspace: self) }
        mobile.retain(Set(panes.filter(\.shareable).map(\.id)))
        if selectorChoices.keys.contains(where: { !ids.contains($0) }) {
            selectorChoices = selectorChoices.filter { ids.contains($0.key) }
        }
        if agents.keys.contains(where: { !ids.contains($0) }) {
            agents = agents.filter { ids.contains($0.key) }
        }
        for (id, view) in views where !ids.contains(id) {
            if id == detached, let native = view as? EmbeddedWindow {
                native.stop(preserving: false, detach: true)
            } else { release(view) }
        }
        WindowJournal.release(keeping: ids, settings: settings)
        if let leases = settings.leases, leases.keys.contains(where: { !ids.contains($0) }) {
            for (id, lease) in leases where id != detached && views[id] == nil && !ids.contains(id) && state?.panes.contains(where: { $0.id == id }) == true {
                if settings.allowsLease(lease) { lease.close() }
            }
            settings.leases = leases.filter { ids.contains($0.key) }
        }
        views = views.filter { ids.contains($0.key) }
        retireLanguageWorkers(keeping: ids)
        editors = editors.filter { ids.contains($0.key) }
        for pane in panes where pane.type == "editor" {
            editors[pane.id]?.finishNavigation(pane)
        }
        if !codeHistory.isEmpty {
            let spaces = Set(next.spaces.map(\.id))
            codeHistory = codeHistory.filter { spaces.contains($0.key) }
        }
        if let jump = pendingJump, next.pane.type == "editor", next.pane.machine == jump.host,
           next.pane.directory == jump.directory, next.pane.source == jump.path {
            jumps[next.pane.id] = jump.point
            pendingJump = nil
        }
        if jumps.keys.contains(where: { !ids.contains($0) }) { jumps = jumps.filter { ids.contains($0.key) } }
        if let target = showTreeForFile, next.pane.type == "editor",
           (next.pane.machine, next.pane.directory, next.pane.source) == target {
            setTree(true, for: next.pane)
            editors[next.pane.id]?.wantsTree = false
            showTreeForFile = nil
        }
        let prior = state?.attention ?? []
        for pane in panes where pane.isTerminal && views[pane.id] == nil {
            views[pane.id] = TerminalView(pane, workspace: self)
        }
        state = next
        themeRunner.refresh(self)
        if initialLoad { mergeRepeatedReviews(next) }
        updateBadge()
        if let banner, !next.attention.contains(where: { $0.id == banner.id }) { self.banner = nil }
        if settings.notifications != false, !initialLoad {
            let remaining = Set(next.attention.map(\.id))
            PanelNotices.shared.clear(prior.map(\.id).filter { !remaining.contains($0) })
            for item in next.attention where !prior.contains(where: { $0.id == item.id && $0.message == item.message }) {
                present(item)
            }
        }
        if changed { focusView(next.pane.id) }
    }

    // Old versions could create multiple standalone Changes tabs. Keep the
    // active one and merge progress. Respect named tabs and intentional splits.
    private func mergeRepeatedReviews(_ snapshot: WorkspaceSnapshot) {
        for space in snapshot.spaces {
            var keep = [[String]: String]()
            for tab in [space.selected] + space.tabs.filter({ $0.id != space.active }) {
                let node = tab.root
                guard node.children == nil, node.type == "review", node.label.isEmpty,
                      node.message.isEmpty, tab.name.isEmpty else { continue }
                let key = [node.machine, node.directory]
                if let id = keep[key] {
                    if let viewed = settings.reviews?[node.id] {
                        settings.reviews?[id, default: [:]].merge(viewed) { existing, _ in existing }
                    }
                    send(["close", tab.id])
                } else {
                    keep[key] = node.id
                }
            }
        }
    }

    private func updateBadge() {
        let count = state?.attention.count ?? 0
        NSApp.dockTile.badgeLabel = settings.notifications == false || count == 0 ? nil : String(count)
    }

    func playAlert(done: Bool) {
        let name = done ? "done" : "request"
        guard let url = Bundle.main.url(forResource: name, withExtension: "mp3", subdirectory: "Herdr"),
              let sound = NSSound(contentsOf: url, byReference: false) else { return }
        alertSound = sound
        let played = sound.play()
        #if DEBUG
        if ProcessInfo.processInfo.environment["YAM_PRINT_WINDOW"] != nil {
            FileHandle.standardError.write(Data("YAM \(name) playback \(played)\n".utf8))
        }
        #endif
    }

    private func present(_ item: Node) {
        let looking = state?.pane.id == item.id && window?.isKeyWindow == true &&
            window?.occlusionState.contains(.visible) == true && window?.attachedSheet == nil
        let done = item.message.hasSuffix("finished its turn")
        if settings.sounds != false && (!done || !looking) { playAlert(done: done) }
        guard !looking else { return }
        PanelNotices.shared.post(item.id, finished: done, sound: false)
        banner = item
        if !NSApp.isActive { NSApp.requestUserAttention(.informationalRequest) }
        dismissBanner?.cancel()
        dismissBanner = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            self?.banner = nil
        }
    }

    // AppKit can remove the previous document after SwiftUI has already
    // asked the new one to take focus. Repair only an empty responder chain.
    func reconcileEditorFocus(in window: NSWindow) {
        guard window.isKeyWindow, window.attachedSheet == nil,
              let pane = state?.pane, pane.type == "editor",
              window.firstResponder == nil || window.firstResponder === window ||
              window.firstResponder === window.contentView || window.firstResponder === views[pane.id],
              !searching, !settingsOpen, !editorShortcuts, chooser == nil,
              projectSearch == nil, originalView == nil,
              let model = editors[pane.id], model.ready, !model.wantsTree,
              let text = model.editor, text.window === window,
              !text.isHiddenOrHasHiddenAncestor else { return }
        model.focusEditor()
    }

    // Window activation, SwiftUI mounting and tmux attachment can finish
    // in any order. Repair an empty responder chain only in the key window.
    // A search field, sheet or another panel must keep its keyboard focus.
    func reconcileTerminalFocus() {
        guard let window, let pane = state?.pane,
              let terminal = views[pane.id] as? TerminalView else { return }
        if window.isKeyWindow, window.attachedSheet == nil, terminal.window === window,
           !terminal.isHiddenOrHasHiddenAncestor, !searching, !settingsOpen, chooser == nil,
           projectSearch == nil, originalView == nil,
           window.firstResponder == nil || window.firstResponder === window || window.firstResponder === window.contentView {
            window.makeFirstResponder(terminal)
        }
        let focused = terminal.window === window && window.isKeyWindow && window.firstResponder === terminal
        terminal.setFocused(focused)
        if traceFocus {
            let owner = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            NSLog("YAM focus active=\(NSApp.isActive) key=\(window.isKeyWindow) mounted=\(terminal.window === window) owner=\(owner) focused=\(focused)")
        }
    }

    private let traceFocus = ProcessInfo.processInfo.environment["YAM_TRACE_FOCUS"] == "1"

    func focusView(_ id: String) {
        DispatchQueue.main.async { [weak self] in
            guard self?.state?.pane.id == id, let view = self?.views[id], let window = view.window else { return }
            if self?.state?.pane.type == "selector" { window.makeFirstResponder(nil) }
            else if let terminal = view as? TerminalView { window.makeFirstResponder(terminal) }
            else if let editor = self?.editors[id] { editor.focusEditor() }
            else if let browser = view as? BrowserView { browser.focus() }
            else if let embedded = view as? EmbeddedWindow { window.makeFirstResponder(embedded) }
        }
    }

    func send(_ args: [String]) {
        guard process.isRunning else { return }
        do {
            let data = try JSONEncoder().encode(args)
            try input.fileHandleForWriting.write(contentsOf: data + Data([10]))
        } catch { self.error = error.localizedDescription }
    }

    func focus(_ id: String) {
        if state?.pane.id == id && state?.pane.message.isEmpty == true { focusView(id) }
        else { send(["focus", id]) }
    }

    func nextPane(_ step: Int) {
        guard let tab = state?.tab else { return }
        let list = tab.root.leaves
        let index = list.firstIndex { $0.id == tab.active } ?? 0
        focus(list[(index + step + list.count) % list.count].id)
    }

    func toggleSpaces() { sidebar = sidebar == nil ? "Spaces" : nil }

    func create(_ operation: String, _ args: [String] = []) {
        create(operation, args, from: chooserTarget)
        chooser = nil
    }

    func create(_ operation: String, _ args: [String] = [], from id: String?) {
        let prefix = operation == "down" ? ["split", "--down"] : [operation]
        send((id.map { ["--from", $0] } ?? []) + prefix + (args.isEmpty ? ["--default-panel"] : args))
    }

    func rename(_ id: String, _ name: String) {
        let alert = NSAlert()
        alert.messageText = "Rename"
        if state?.spaces.contains(where: { $0.id == id }) == true {
            alert.informativeText = "Leave the name blank to follow the agent’s work title."
        }
        let input = NSTextField(string: name)
        input.frame.size = NSSize(width: 300, height: 25)
        alert.accessoryView = input
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = input
        if alert.runModal() == .alertFirstButtonReturn {
            send(["rename", id, input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)])
        }
    }

    func close(_ id: String) {
        guard let state else { return }
        let panes = state.spaces.flatMap { space in
            space.tabs.flatMap { tab in
                tab.root.leaves.filter { $0.id == id || tab.id == id || space.id == id }
            }
        }
        let documents = panes.compactMap { editors[$0.id] }
        if documents.contains(where: \.saving) {
            error = "Finish saving before closing these files."
            return
        }
        let dirty = documents.filter(\.dirty)
        let space = state.spaces.first { $0.id == id }
        let confirm = space == nil ? settings.confirmClose == true : settings.confirmSpaceClose != false
        if !dirty.isEmpty || confirm {
            let alert = NSAlert()
            alert.messageText = "Close \(panes.count == 1 ? panes[0].display : "\(panes.count) panes")?"
            var reasons: [String] = []
            if let space {
                alert.messageText = "Close space “\(space.name)”?"
                reasons.append("This closes every tab and panel in the space (\(panes.count) total).")
            }
            if panes.contains(where: \.isTerminal) { reasons.append("Closing ends the selected terminal sessions. Quitting YAM keeps them running.") }
            if !dirty.isEmpty { reasons.append("Unsaved edits will be discarded in " + dirty.map { $0.pane.display }.joined(separator: ", ") + ".") }
            alert.informativeText = reasons.joined(separator: "\n")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Close")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            for document in dirty { try? FileManager.default.removeItem(at: document.draftURL) }
        }
        send(["close", id])
    }

    private func release(_ view: NSView) {
        (view as? BrowserView)?.stop(preserving: stopping)
        (view as? EmbeddedWindow)?.stop(preserving: stopping)
    }

    func stop() {
        guard !stopping else { return }
        stopping = true
        guard state != nil || process.isRunning else { return }
        mobile.stop(quitting: true)
        themeRunner.stop()
        saveLayoutTask?.cancel()
        saveLayout()
        var selections = settings.selections ?? [:]
        for editor in editors.values {
            editor.flush()
            if let view = editor.editor { selections[editor.pane.id] = view.selectedRange() }
        }
        settings.selections = selections
        languageWorkers.removeAll()
        for view in views.values { release(view) }
        if let state {
            WindowJournal.release(keeping: [], settings: settings)
            WindowJournal.flush()
            for pane in state.panes where views[pane.id] == nil {
                if let lease = settings.leases?[pane.id], settings.allowsLease(lease) { lease.close() }
            }
        }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        views.removeAll()
    }
}
