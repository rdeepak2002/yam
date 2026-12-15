import SwiftUI

// Track visible row bounds through scrolling, reordering and theme changes.
struct SpaceDropRegion: NSViewRepresentable {
    let workspace: Workspace
    let id: String
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        workspace.dropRegions.setObject(view, forKey: id as NSString)
    }
}

extension Workspace {
    func attachDroppedWindow(_ window: CGWindowID, pid: pid_t, target: String) {
        Task { [weak self] in
            do {
                guard let item = try await WindowSource.windows(visibleOnly: true).first(where: {
                    $0.window == window && $0.pid == pid
                }) else { throw AttachError(reason: "The window is no longer available.") }
                guard let self, let state, let destination = state.spaces.first(where: { $0.selected.selected.id == target }),
                      self.window?.attachedSheet == nil else { return }
                guard settings.access.windows, settings.access.chrome || item.bundle != Permission.chromeID else {
                    throw AttachError(reason: "Enable this app in Settings → Permissions before attaching it.")
                }
                if let existing = state.panes.first(where: { source(for: $0)?.window == window }) {
                    focus(existing.id)
                } else {
                    create(destination.selected.selected.type == "selector" ? "choose" : "split", ["window", "--value", item.encoded], from: target)
                }
                self.window?.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            } catch { self?.error = error.localizedDescription }
        }
    }

    func dropApplication(_ url: URL) {
        guard settings.access.windows, let target = state?.pane.id, window?.attachedSheet == nil else { return }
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
    private var armed: String?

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
        if workspace?.receivingWindow == true { workspace?.receivingWindow = false }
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
              let state = workspace.state else {
            badge?.orderOut(nil)
            armed = nil
            if workspace.receivingWindow { workspace.receivingWindow = false }
            return
        }
        if !workspace.receivingWindow { workspace.receivingWindow = true }

        var hovered: (Space, CGRect)?
        if workspace.sidebar != nil {
            for space in state.spaces {
                guard let view = workspace.dropRegions.object(forKey: space.id as NSString), view.window === host,
                      !view.isHiddenOrHasHiddenAncestor else { continue }
                let rect = host.convertToScreen(view.convert(view.visibleRect, to: nil))
                guard rect.height >= 24 else { continue }
                if rect.contains(mouse) { hovered = (space, rect); break }
                // Advertise the destination on the active row immediately,
                // even when the moving window obscures the sidebar.
                if space.id == state.active { hovered = (space, rect) }
            }
        }
        // Keep a small in-canvas target for a collapsed sidebar. Ordinary
        // moves over the editor or the title bar shouldn't attach windows.
        if workspace.sidebar == nil {
            hovered = (state.space, CGRect(x: host.frame.midX - 136, y: host.frame.midY - 23, width: 272, height: 46))
        }
        guard let (space, area) = hovered else {
            badge?.orderOut(nil)
            armed = nil
            return
        }
        let destination = space.selected.selected.id
        let inside = area.contains(mouse)
        if releasing {
            if inside && armed == destination && badge?.isVisible == true {
                workspace.attachDroppedWindow(drag.id, pid: drag.pid, target: destination)
            }
            return
        }
        if badge == nil {
            let panel = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.ignoresMouseEvents = true
            panel.backgroundColor = .clear
            panel.isOpaque = false
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 13, weight: .semibold)
            label.lineBreakMode = .byTruncatingMiddle
            label.alignment = .center
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer?.cornerRadius = 7
            panel.contentView?.addSubview(label)
            badge = panel
        }
        guard let badge, let view = badge.contentView, let label = view.subviews.first as? NSTextField else { return }
        let next = inside ? destination : nil
        if armed != next || !badge.isVisible || badge.frame != area {
            badge.setFrame(area, display: false)
            let color = NSColor(Ink.accent).usingColorSpace(.sRGB) ?? .systemBlue
            let light = 0.2126 * color.redComponent + 0.7152 * color.greenComponent + 0.0722 * color.blueComponent > 0.58
            view.layer?.backgroundColor = (inside ? color : NSColor(Ink.chrome)).cgColor
            view.layer?.borderWidth = 2
            view.layer?.borderColor = color.cgColor
            label.textColor = inside ? (light ? .black : .white) : NSColor(Ink.text)
            label.stringValue = inside ? "Drop into \(space.name)" : "Drag here to attach"
            label.frame = NSRect(x: 7, y: (area.height - 17) / 2, width: area.width - 14, height: 17)
            badge.orderFrontRegardless()
        }
        armed = next
    }
}
