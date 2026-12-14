import AppKit
import Combine

struct WorkspaceSnapshot: Decodable {
    let active: String
    let spaces: [Space]
    var space: Space { spaces.first { $0.id == active } ?? spaces[0] }
    var tab: Tab { space.selected }
    var pane: Node { tab.selected }
    var panes: [Node] { spaces.flatMap { $0.tabs.flatMap { $0.root.leaves } } }
    var attention: [Node] { panes.filter { !$0.message.isEmpty } }
}

struct Space: Decodable, Identifiable {
    let id, name, active: String
    let tabs: [Tab]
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
        let labels = root.leaves.map { $0.appSource?.application ?? ($0.isTerminal && $0.type == "command" ? "Terminal" : $0.display) }
        var seen = Set<String>()
        return labels.filter { seen.insert($0).inserted }.map { label in
            let count = labels.filter { $0 == label }.count
            return count == 1 ? label : "\(label) × \(count)"
        }.joined(separator: " · ")
    }
}

struct Node: Decodable, Identifiable {
    struct Launch: Decodable {
        let application: String
        let file, url: String?
    }
    let launch: Launch?
    let id: String
    let children: [Node]?
    let down: Bool?
    let ratio: Double?
    let via: String?
    private let kind, host, cwd, name, title, alert, value: String?

    var leaves: [Node] { children?.flatMap(\.leaves) ?? [self] }
    var type: String { kind ?? "shell" }
    var machine: String { host ?? "local" }
    var directory: String { cwd ?? "~" }
    var label: String { name ?? "" }
    var message: String { alert ?? "" }
    var source: String { value ?? "" }
    var appSource: WindowSource? { type == "window" ? WindowSource.decode(source) : nil }
    var isTerminal: Bool { ["shell", "codex", "claude", "pi", "command"].contains(type) }
    var display: String {
        if !label.isEmpty { return label }
        if let title, !title.isEmpty, title != "localhost", title != ProcessInfo.processInfo.hostName, !title.hasSuffix(".local") {
            return title
        }
        switch type {
        case "shell": return "Terminal"
        case "editor": return source.isEmpty ? "Editor" : (source as NSString).lastPathComponent
        case "review": return "Changes"
        case "window": return appSource?.display ?? "Application"
        default: return type.capitalized
        }
    }
    var symbol: String {
        switch type {
        case "codex": "hexagon"
        case "claude": "sun.max"
        case "pi": "pi"
        case "browser": "globe"
        case "window": "macwindow"
        case "editor": "doc.text"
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
            minimums = layout.minimums
            sidebar = layout.sidebar
            sidebarWidth = min(440, max(160, layout.width))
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
                                     collapsed: collapsed, zoom: zoom, minimums: minimums)
        if layout != settings.layout { settings.layout = layout }
    }

    private var interactingWith: pid_t?
    private var showingOriginal = false

    // Cover a native source only while the workspace, or the app explicitly
    // focused through the pane, is active. One owner avoids overlapping timers
    // restoring different window levels when the user switches panes quickly.
    func cover(_ pid: pid_t? = nil) {
        showingOriginal = false
        interactingWith = pid
        updateOrder()
    }

    func revealOriginal() {
        showingOriginal = true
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
        let protect = !showingOriginal && embedded && focused && visible
        let target = protect ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1) : .normal
        if window.level != target { window.level = target }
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

    @Published var agents = [String: String]()
    @Published var settingsOpen = false
    @Published var settings = Settings.load() {
        didSet {
            do { try settings.save() } catch { self.error = error.localizedDescription }
            if oldValue.fitApps != settings.fitApps {
                for case let view as EmbeddedWindow in views.values { view.fit() }
            }
        }
    }
    @Published var connections = [String: Connection]()
    @Published var minimums = [String: CGSize]() { didSet { scheduleLayoutSave() } }
    @Published var state: WorkspaceSnapshot?
    @Published var error: String?
    @Published var sidebar: String? = "Spaces" { didSet { scheduleLayoutSave() } }
    @Published var sidebarWidth: CGFloat = 222 { didSet { scheduleLayoutSave() } }
    @Published var collapsed = Set<String>() { didSet { scheduleLayoutSave() } }
    @Published var zoom: String? { didSet { scheduleLayoutSave() } }
    @Published var chooser: String?
    @Published var modifier: NSEvent.ModifierFlags = []
    @Published var searching = false
    var views: [String: NSView] = [:]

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
        struct Agent: Decodable { let id, name: String }
        let agent: Agent?
        let state: WorkspaceSnapshot?
        let error: String?
        let connection: Connection?
    }

    func start() {
        process.executableURL = Paths.executable
        process.arguments = ["serve"]
        process.standardInput = input
        process.standardOutput = output
        let errors = Pipe()
        process.standardError = errors
        process.terminationHandler = { [weak self] process in
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Task { @MainActor in
                guard let self, !self.stopping else { return }
                self.error = message.isEmpty ? "Workspace service stopped (\(process.terminationStatus))" : message
            }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] file in
            let data = file.availableData
            if data.isEmpty { file.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.receive(data) }
        }
        do { try process.run() }
        catch { self.error = error.localizedDescription }
    }

    private func receive(_ data: Data) {
        buffer.append(data)
        while let index = buffer.firstIndex(of: 10) {
            let line = buffer.prefix(upTo: index)
            buffer.removeSubrange(...index)
            do {
                let event = try JSONDecoder().decode(Event.self, from: line)
                if let error = event.error { self.error = error }
                if let connection = event.connection {
                    connections[connection.id] = connection
                    if connection.phase != "ready" { agents.removeValue(forKey: connection.id) }
                }
                if let agent = event.agent {
                    agents[agent.id] = agent.name.isEmpty ? nil : agent.name
                    if !agent.name.isEmpty, let node = state?.panes.first(where: { $0.id == agent.id }) {
                        (views[agent.id] as? TerminalView)?.promoteCaption(node.display)
                    }
                }
                if let next = event.state { update(next) }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func update(_ next: WorkspaceSnapshot) {
        let changed = state?.pane.id != next.pane.id
        if let zoom, zoom != next.pane.id || next.tab.root.children == nil { self.zoom = nil }
        let ids = Set(next.panes.map(\.id))
        let spaces = Set(next.spaces.map(\.id))
        if !collapsed.isSubset(of: spaces) { collapsed.formIntersection(spaces) }
        let browsers = Set(next.panes.filter { $0.type == "browser" }.map(\.id))
        if Set(settings.browsers?.keys.map { $0 } ?? []) != browsers {
            var choices = (settings.browsers ?? [:]).filter { browsers.contains($0.key) }
            for id in browsers where choices[id] == nil {
                choices[id] = BrowserChoice(engine: settings.browser ?? .webKit)
            }
            settings.browsers = choices
        }
        if settings.fitApps {
            // Chrome refuses widths below 500 pt on the current test machine.
            // Reserve that width before the first native frame arrives.
            for pane in next.panes where minimums[pane.id] == nil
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
        connections = connections.filter { ids.contains($0.key) }
        agents = agents.filter { ids.contains($0.key) }
        for (id, view) in views where !ids.contains(id) { release(view) }
        if let leases = settings.leases, leases.keys.contains(where: { !ids.contains($0) }) {
            for (id, lease) in leases where views[id] == nil && !ids.contains(id) && state?.panes.contains(where: { $0.id == id }) == true {
                lease.close()
            }
            settings.leases = leases.filter { ids.contains($0.key) }
        }
        views = views.filter { ids.contains($0.key) }
        let prior = state?.attention ?? []
        for pane in next.panes where pane.isTerminal && views[pane.id] == nil {
            views[pane.id] = TerminalView(pane, workspace: self)
        }
        state = next
        if next.attention.contains(where: { item in !prior.contains { $0.id == item.id && $0.message == item.message } }) {
            NSApp.requestUserAttention(.informationalRequest)
        }
        NSApp.dockTile.badgeLabel = next.attention.isEmpty ? nil : String(next.attention.count)
        if changed { focusView(next.pane.id) }
    }

    func focusView(_ id: String) {
        DispatchQueue.main.async { [weak self] in
            guard self?.state?.pane.id == id, let view = self?.views[id], let window = view.window else { return }
            if let terminal = view as? TerminalView { window.makeFirstResponder(terminal) }
            else if let browser = view as? BrowserView { window.makeFirstResponder(browser.web) }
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

    func toggle(_ name: String) { sidebar = sidebar == name ? nil : name }

    func create(_ operation: String, _ args: [String] = []) {
        chooser = nil
        let prefix = operation == "down" ? ["split", "--down"] : [operation]
        send(prefix + args)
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
        if panes.contains(where: \.isTerminal) {
            let alert = NSAlert()
            alert.messageText = "Close \(panes.count == 1 ? panes[0].display : "\(panes.count) panes")?"
            alert.informativeText = "Closing ends the selected terminal sessions. Quitting YAM keeps them running."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Close")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        send(["close", id])
    }

    private func release(_ view: NSView) {
        (view as? BrowserView)?.stop()
        (view as? EmbeddedWindow)?.stop()
    }

    func stop() {
        stopping = true
        saveLayoutTask?.cancel()
        saveLayout()
        for view in views.values { release(view) }
        if let state {
            for pane in state.panes where views[pane.id] == nil { settings.leases?[pane.id]?.close() }
        }
        output.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        views.removeAll()
    }
}
