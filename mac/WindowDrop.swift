import AppKit

extension Workspace {
    func attachDroppedWindow(_ window: CGWindowID, pid: pid_t, target: String) {
        Task { [weak self] in
            do {
                guard let item = try await WindowSource.windows(visibleOnly: true).first(where: {
                    $0.window == window && $0.pid == pid
                }) else { throw AttachError(reason: "The window is no longer available.") }
                guard let self, let state, state.pane.id == target, self.window?.attachedSheet == nil else { return }
                guard settings.access.windows, settings.access.chrome || item.bundle != Permission.chromeID else {
                    throw AttachError(reason: "Enable this app in Settings → Permissions before attaching it.")
                }
                if let existing = state.panes.first(where: { source(for: $0)?.window == window }) {
                    focus(existing.id)
                } else {
                    create(state.pane.type == "selector" ? "choose" : "split", ["window", "--value", item.encoded], from: target)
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
        guard node.type == "window", !detaching.contains(node.id) else { return }
        guard let view = views[node.id] as? EmbeddedWindow, view.canDetach else {
            error = "Wait for the app window to connect before detaching it."
            return
        }
        // Only release the native window after the workspace acknowledges
        // the close. A failed state save must leave the mounted view usable.
        detaching.insert(node.id)
        send(["close", node.id])
    }
}

/// Title-bar drags are window moves, not pasteboard drags. Watch only mouse
/// movement, verify that the same window moved with the pointer and require
/// release over an explicit target. No input is intercepted or posted.
@MainActor
final class WindowDrop {
    private weak var workspace: Workspace?
    private var monitor: Any?
    private var drag: (pid: pid_t, id: CGWindowID, frame: CGRect, start: CGPoint, target: String)?
    private var badge: NSPanel?
    private var tracker: Timer?
    private var armed = false

    func start(_ workspace: Workspace) {
        self.workspace = workspace
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) {
            [weak self] _ in self?.handle(starting: true)
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        reset()
    }

    private func reset() {
        tracker?.invalidate()
        tracker = nil
        badge?.orderOut(nil)
        badge = nil
        drag = nil
        armed = false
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
                      point.y - frame.minY < 84, frame.width >= 100, frame.height >= 60 else { break }
                drag = (pid, id, frame, point, target)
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
        guard host.frame.insetBy(dx: -40, dy: -40).contains(mouse) else {
            badge?.orderOut(nil)
            armed = false
            return
        }
        let dx = point.x - drag.start.x, dy = point.y - drag.start.y
        guard hypot(dx, dy) > 10, let now = windowFrame(drag.id, owner: drag.pid),
              abs(now.minX - drag.frame.minX - dx) < 8, abs(now.minY - drag.frame.minY - dy) < 8,
              now.size == drag.frame.size else { return }
        let area = CGRect(x: host.frame.midX - 138, y: host.frame.maxY - 82, width: 276, height: 70)
        let inside = area.contains(mouse)
        if releasing {
            if inside && armed && badge?.isVisible == true {
                workspace.attachDroppedWindow(drag.id, pid: drag.pid, target: target)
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
            let label = NSTextField(labelWithString: "Drop window here to attach")
            label.font = .systemFont(ofSize: 15, weight: .semibold)
            label.textColor = .white
            label.alignment = .center
            label.frame = NSRect(x: 0, y: 25, width: area.width, height: 20)
            panel.contentView?.wantsLayer = true
            panel.contentView?.layer?.cornerRadius = 17
            panel.contentView?.addSubview(label)
            badge = panel
        }
        if armed != inside || badge?.isVisible != true {
            badge?.contentView?.layer?.backgroundColor = (inside ? NSColor.systemBlue : NSColor(white: 0.13, alpha: 0.94)).cgColor
            badge?.orderFrontRegardless()
        }
        armed = inside
    }
}
