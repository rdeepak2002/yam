import SwiftUI

struct AppDropRegion: NSViewRepresentable {
    let drop: WindowDrop
    let tabs: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        if tabs { drop.tabs = view } else { drop.canvas = view }
    }
}

struct AppDropTarget: Equatable {
    let zone: AppDropLayout.Zone
    let tab: String
    let pane: String
    init(_ zone: AppDropLayout.Zone, in state: WorkspaceSnapshot) {
        self.zone = zone
        tab = state.tab.id
        pane = state.pane.id
    }
}

extension Workspace {
    func attachDroppedWindow(_ window: CGWindowID, pid: pid_t, target: AppDropTarget) {
        Task { [weak self] in
            do {
                guard let item = try await WindowSource.windows(visibleOnly: true).first(where: {
                    $0.window == window && $0.pid == pid
                }) else { throw AttachError(reason: "The window is no longer available.") }
                guard let self, let state, state.tab.id == target.tab, state.pane.id == target.pane,
                      self.window?.attachedSheet == nil else { return }
                guard settings.access.windows, settings.access.chrome || item.bundle != Permission.chromeID else {
                    throw AttachError(reason: "Enable this app in Settings → Permissions before attaching it.")
                }
                if let existing = state.panes.first(where: { source(for: $0)?.window == window }) {
                    focus(existing.id)
                } else {
                    let operation = target.zone.operation(empty: state.pane.type == "selector")
                    create(operation, ["window", "--value", item.encoded], from: target.pane)
                }
                self.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch { self?.error = error.localizedDescription }
        }
    }

    func dropApplication(_ url: URL, into destination: AppDropTarget? = nil) {
        guard settings.access.windows, let state, window?.attachedSheet == nil else { return }
        let target = destination ?? AppDropTarget(.panel, in: state)
        let path = url.resolvingSymlinksInPath()
        let pids = Set(NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.resolvingSymlinksInPath().path == path.path && $0.processIdentifier != getpid()
        }.map(\.processIdentifier))
        guard !pids.isEmpty else { error = "Open the app first, then drag it into YAM."; return }
        // A Finder drop must never run a downloaded executable.
        Task { [weak self] in
            do {
                let items = try await WindowSource.windows(visibleOnly: true).filter { pids.contains($0.pid) }
                let ordered = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]] ?? []
                for info in ordered {
                    if let id = info[kCGWindowNumber as String] as? CGWindowID,
                       let item = items.first(where: { $0.window == id }) {
                        self?.attachDroppedWindow(id, pid: item.pid, target: target)
                        return
                    }
                }
                self?.error = "Show a window of the app on this desktop and try again."
            } catch { self?.error = error.localizedDescription }
        }
    }

    func detach(_ node: Node) {
        guard node.type == "window" else { return }
        guard let view = views[node.id] as? EmbeddedWindow, view.canDetach else {
            error = "Wait for the app window to connect before detaching it."
            return
        }
        // The service returns the detach ID with the committed snapshot.
        // A failed close leaves this window mounted and usable.
        send(["_detach", node.id])
    }
}

/// Title-bar drags are window moves, not pasteboard drags. Watch only mouse
/// movement, verify that the same window moved with the pointer and require
/// release over an explicit target. No input is intercepted or posted.
@MainActor
final class WindowDrop {
    private weak var workspace: Workspace?
    private var monitor: Any?
    private var drag: (pid: pid_t, id: CGWindowID, move: WindowMove, target: String)?
    private var badge: NSPanel?
    private var tracker: Timer?
    private var buttonWatch: Timer?
    private var pressed = false
    private var armed: AppDropTarget?
    weak var tabs: NSView?
    weak var canvas: NSView?

    func start(_ workspace: Workspace) {
        self.workspace = workspace
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) {
            [weak self] _ in
            guard let self else { return }
            pressed = true
            handle(starting: true)
        }
        // A native title-bar press may be swallowed by WindowServer. Sample
        // the button cheaply, only enumerating windows on a rising edge.
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let down = NSEvent.pressedMouseButtons & 1 != 0
                if down && !self.pressed && self.drag == nil && !NSApp.isActive { self.handle(starting: true) }
                self.pressed = down
            }
        }
        buttonWatch = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        buttonWatch?.invalidate()
        buttonWatch = nil
        monitor = nil
        reset()
    }

    private func reset() {
        tracker?.invalidate()
        tracker = nil
        badge?.orderOut(nil)
        badge = nil
        drag = nil
        armed = nil
    }

    private func handle(starting: Bool) {
        guard let workspace, let host = workspace.window, workspace.settings.access.windows,
              host.isVisible, !host.isMiniaturized, !NSApp.isHidden, host.attachedSheet == nil,
              let target = workspace.state?.pane.id, let primary = NSScreen.screens.first else {
            if drag != nil { reset() }
            return
        }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: primary.frame.maxY - mouse.y)
        if starting {
            reset()
            guard host.occlusionState.contains(.visible),
                  let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                    as? [[String: Any]] else { return }
            for info in entries where info[kCGWindowLayer as String] as? Int == 0 {
                guard let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: bounds), frame.contains(point) else { continue }
                guard let id = info[kCGWindowNumber as String] as? CGWindowID,
                      let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != getpid(),
                      let move = WindowMove(frame: frame, start: point) else { break }
                drag = (pid, id, move, target)
                // WindowServer can consume the remainder of a title-bar drag.
                let timer = Timer(timeInterval: 1.0 / 40, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.handle(starting: false) }
                }
                tracker = timer
                RunLoop.main.add(timer, forMode: .common)
                break
            }
            return
        }
        guard let drag else { return }
        let releasing = NSEvent.pressedMouseButtons & 1 == 0
        defer { if releasing { reset() } }
        guard drag.target == target else { reset(); return }
        guard host.frame.contains(mouse), drag.move.follows(point, current: windowFrame(drag.id, owner: drag.pid)),
              let (destination, frame) = hit(mouse) else { disarm(); return }
        if releasing {
            if armed == destination && badge?.isVisible == true {
                workspace.attachDroppedWindow(drag.id, pid: drag.pid, target: destination)
            }
        } else { highlight(destination, frame) }
    }

    private func hit(_ point: CGPoint) -> (AppDropTarget, CGRect)? {
        guard let workspace, let state = workspace.state, let host = workspace.window,
              host.attachedSheet == nil, workspace.settings.access.windows,
              let tabs, let canvas, tabs.window === host, canvas.window === host,
              !tabs.isHiddenOrHasHiddenAncestor, !canvas.isHiddenOrHasHiddenAncestor else { return nil }
        func rect(_ view: NSView) -> CGRect {
            host.convertToScreen(view.convert(AppDropLayout.visibleBounds(of: view), to: nil))
        }
        let layout = AppDropLayout(tabs: rect(tabs), workspace: rect(canvas))
        guard let item = layout.destination(at: point) else { return nil }
        return (AppDropTarget(item.zone, in: state), item.frame)
    }

    private func disarm() {
        badge?.orderOut(nil)
        armed = nil
    }

    private func highlight(_ target: AppDropTarget, _ area: CGRect) {
        if armed == target, badge?.frame == area, badge?.isVisible == true { return }
        let panel = badge ?? NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        let color = NSColor(Ink.accent).usingColorSpace(.sRGB) ?? .systemBlue
        let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent > 0.58
        let view = NSView(frame: CGRect(origin: .zero, size: area.size))
        view.wantsLayer = true
        view.layer?.cornerRadius = 7
        view.layer?.backgroundColor = color.withAlphaComponent(0.12).cgColor
        view.layer?.borderWidth = 2
        view.layer?.borderColor = color.cgColor
        let label = NSTextField(labelWithString: target.zone == .tab ? "New tab" : "New panel")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = light ? .black : .white
        label.alignment = .center
        let pill = NSView(frame: CGRect(x: (area.width - 108) / 2, y: (area.height - 25) / 2, width: 108, height: 25))
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 12
        pill.layer?.backgroundColor = color.cgColor
        label.frame = pill.bounds.insetBy(dx: 4, dy: 4)
        pill.addSubview(label)
        view.addSubview(pill)
        panel.setFrame(area, display: false)
        panel.contentView = view
        panel.orderFrontRegardless()
        badge = panel
        armed = target
    }

    // Finder also sends file URLs to the terminal for image pastes. Only
    // claim an app bundle, leaving every other drag with its original view.
    func finder(_ sender: NSDraggingInfo, perform: Bool = false) -> Bool? {
        guard let url = applicationURL(sender) else { return nil }
        guard sender.draggingSourceOperationMask.contains(.copy), let host = workspace?.window, sender.draggingDestinationWindow === host,
              let (destination, frame) = hit(host.convertPoint(toScreen: sender.draggingLocation)) else {
            disarm()
            return false
        }
        if perform {
            defer { disarm() }
            guard destination == armed else { return false }
            workspace?.dropApplication(url, into: destination)
        } else { highlight(destination, frame) }
        return true
    }

    func exitFinder() {
        if drag == nil { disarm() }
    }
}

@MainActor
func applicationURL(_ sender: NSDraggingInfo) -> URL? {
    guard let items = sender.draggingPasteboard.pasteboardItems, items.count == 1,
          let path = items[0].string(forType: .fileURL), let url = URL(string: path),
          url.isFileURL, url.pathExtension.lowercased() == "app" else { return nil }
    return url
}

final class WorkspaceHost: NSHostingView<Startup> {
    private var drop: WindowDrop { rootView.workspace.windowDrop }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let accept = drop.finder(sender) { return accept ? .copy : [] }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let accept = drop.finder(sender) { return accept ? .copy : [] }
        return super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        drop.exitFinder()
        super.draggingExited(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if applicationURL(sender) != nil { return true }
        return super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        drop.finder(sender, perform: true) ?? super.performDragOperation(sender)
    }
}
