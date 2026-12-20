import AppKit
import GhosttyKit
import SwiftUI

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let workspace = Workspace()
    var window: NSWindow!
    var monitor: Any?
    private var appearanceObserver: NSKeyValueObservation?
    private var tabChord = false
    private var pendingFocus: String?
    private var bufferedKeys = [NSEvent]()
    private var termination: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        workspace.applyAppearance()
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in
                guard let workspace = self?.workspace else { return }
                workspace.applyPalette()
                workspace.themeRunner.refresh(workspace)
            }
        }
        signal(SIGPIPE, SIG_IGN)
        NSWindow.allowsAutomaticWindowTabbing = false
        setupMenus()
        workspace.configureNotices()
        let frame = NSRect(x: 0, y: 0, width: 1300, height: 810)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.title = "YAM"
        workspace.window = window
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(activeAppChanged),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)
        window.delegate = self
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: 800, height: 460)
        window.acceptsMouseMovedEvents = true
        // An opaque cover can cause the borrowed app to suspend rendering.
        window.isOpaque = false
        window.alphaValue = 0.999
        window.backgroundColor = NSColor(Ink.chrome)
        window.isReleasedWhenClosed = false
        let content = WorkspaceHost(rootView: Startup(workspace: workspace))
        content.registerForDraggedTypes([.fileURL])
        content.sizingOptions = []
        window.contentView = content
        window.center()
        if let frame = workspace.settings.layout?.frame, !frame.isEmpty {
            window.setFrame(from: frame)
        } else if ProcessInfo.processInfo.environment["YAM_HOME"] == nil {
            window.setFrameAutosaveName("YAM.Workspace")
        }
        signal(SIGTERM, SIG_IGN)
        let signalSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        // terminateLater runs a nested AppKit loop. Enter it outside the
        // dispatch callback so pending main-queue launches can finish.
        signalSource.setEventHandler {
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
        signalSource.resume()
        termination = signalSource
        window.makeKeyAndOrderFront(nil)
        workspace.windowDrop.start(workspace)
        positionControls()
        if ProcessInfo.processInfo.environment["YAM_PRINT_WINDOW"] == nil {
            NSApp.activate(ignoringOtherApps: true)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            self?.handle(event) ?? false ? nil : event
        }
        if ProcessInfo.processInfo.environment["YAM_PRINT_WINDOW"] != nil {
            FileHandle.standardOutput.write(Data("YAM_WINDOW=\(window.windowNumber)\n".utf8))
        }
    }

    private func positionControls() {
        guard !window.styleMask.contains(.fullScreen) else { return }
        for (index, type) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(type), let parent = button.superview else { continue }
            var point = button.frame.origin
            point.x = CGFloat(14 + 20 * index)
            point.y = parent.isFlipped ? 15 : parent.bounds.height - 29
            button.setFrameOrigin(point)
        }
    }
    func windowDidEndSheet(_ notification: Notification) {
        if let pane = workspace.state?.pane { workspace.focusView(pane.id) }
    }
    // A window can keep its first responder when another app or sheet takes
    // the keyboard. Ghostty tracks app focus and surface focus separately.
    func windowDidBecomeKey(_ notification: Notification) {
        (window.firstResponder as? TerminalView)?.setFocused(true)
        workspace.reconcileTerminalFocus()
        workspace.reconcileEditorFocus(in: window)
    }
    func windowDidResignKey(_ notification: Notification) {
        tabChord = false
        (window.firstResponder as? EmbeddedWindow)?.cancelPendingTyping()
        (window.firstResponder as? TerminalView)?.setFocused(false)
        if !workspace.modifier.isEmpty { workspace.modifier = [] }
    }
    func windowDidChangeOcclusionState(_ notification: Notification) {
        workspace.themeRunner.suspended = !window.occlusionState.contains(.visible)
        if !workspace.themeRunner.suspended { workspace.themeRunner.refresh(workspace) }
    }
    func windowDidMove(_ notification: Notification) {
        workspace.scheduleLayoutSave()
        for case let view as EmbeddedWindow in workspace.views.values { view.followWorkspace(window) }
    }
    func windowDidResize(_ notification: Notification) {
        workspace.scheduleLayoutSave()
        positionControls()
    }
    func windowDidEndLiveResize(_ notification: Notification) { windowDidMove(notification) }
    func windowDidChangeScreen(_ notification: Notification) { windowDidMove(notification) }
    @objc private func activeAppChanged(_ notification: Notification) { workspace.updateOrder() }
    func windowDidEnterFullScreen(_ notification: Notification) {
        workspace.updateOrder()
        workspace.forEachVisibleWindow { $0.fit() }
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        workspace.updateOrder()
        positionControls()
        workspace.forEachVisibleWindow { $0.fit() }
    }
    func windowWillMiniaturize(_ notification: Notification) { workspace.parkWindows(true) }
    func windowDidDeminiaturize(_ notification: Notification) { workspace.parkWindows(false) }
    func applicationDidHide(_ notification: Notification) { workspace.parkWindows(true) }
    func applicationDidUnhide(_ notification: Notification) {
        if !window.isMiniaturized { workspace.parkWindows(false) }
    }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    private func readyToQuit() -> Bool {
        guard workspace.pendingNativeLaunches == 0 else { return false }
        workspace.stop()
        return !WindowPlacement.restoring && !WindowCapture.draining
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !readyToQuit() else { return .terminateNow }
        // Let Launch Services finish reporting a newly created window before
        // stop() closes it, and let capture queues finish shutting down.
        // Bound both waits so an unresponsive service cannot block quit.
        let deadline = ContinuousClock.now + .seconds(2)
        let timer = Timer(timeInterval: 0.05, repeats: true) { timer in
            let ready = MainActor.assumeIsolated { self.readyToQuit() }
            guard ready || ContinuousClock.now >= deadline else { return }
            timer.invalidate()
            MainActor.assumeIsolated { sender.reply(toApplicationShouldTerminate: true) }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        workspace.windowDrop.stop()
        workspace.stop()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        workspace.cover()
        if workspace.state != nil {
            ghostty_app_set_focus(TerminalEngine.shared.app, true)
            workspace.reconcileTerminalFocus()
        }
    }
    func applicationDidResignActive(_ notification: Notification) {
        cancelPendingFocus()
        workspace.modifier = []
        if workspace.state != nil { ghostty_app_set_focus(TerminalEngine.shared.app, false) }
    }

    // A workspace focus request crosses the Rust control pipe. A fast
    // follow-up keystroke must never land in the pane we just left.
    private func switchTo(_ pane: Node) {
        cancelPendingFocus()
        if workspace.state?.pane.id != pane.id && (pane.isTerminal || pane.type == "editor") {
            pendingFocus = pane.id
            Task { [weak self] in
                for _ in 0..<30 {
                    try? await Task.sleep(for: .milliseconds(10))
                    guard let self, pendingFocus == pane.id else { return }
                    guard workspace.state?.pane.id == pane.id,
                          let responder = window.firstResponder as? NSView,
                          let target = workspace.views[pane.id], responder === target || responder.isDescendant(of: target) else { continue }
                    if window.isKeyWindow, window.attachedSheet == nil {
                        for key in bufferedKeys.reversed() { NSApp.postEvent(key, atStart: true) }
                    }
                    break
                }
                if self?.pendingFocus == pane.id { self?.cancelPendingFocus() }
            }
        }
        workspace.focus(pane.id)
    }

    // Until Rust has committed a newly requested panel, keystrokes belong
    // to the new selection. In particular, don't type j or Return into a shell.
    private func createPanel(_ operation: String, from id: String) {
        cancelPendingFocus()
        workspace.create(operation)
        let request = UUID().uuidString
        pendingFocus = request
        Task { [weak self] in
            for _ in 0..<50 {
                try? await Task.sleep(for: .milliseconds(10))
                guard let self, pendingFocus == request else { return }
                guard let pane = workspace.state?.pane, pane.id != id else { continue }
                if pane.isTerminal && (window.firstResponder as? TerminalView) !== workspace.views[pane.id] { continue }
                if window.isKeyWindow, window.attachedSheet == nil {
                    for key in bufferedKeys.reversed() { NSApp.postEvent(key, atStart: true) }
                }
                break
            }
            if self?.pendingFocus == request { self?.cancelPendingFocus() }
        }
    }

    private func cancelPendingFocus() {
        pendingFocus = nil
        bufferedKeys.removeAll()
    }

    private func handle(_ event: NSEvent) -> Bool {
        let applies = event.window === window || (event.type == .flagsChanged && window.isKeyWindow)
        guard applies, window.attachedSheet == nil, let state = workspace.state else { return false }
        // Nonactivating clicks can reach a sibling without a corresponding
        // applicationDidBecomeActive notification.
        if (workspace.originalView != nil || workspace.directView != nil) && [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown].contains(event.type) {
            workspace.cover()
        }
        if [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type) {
            cancelPendingFocus()
            for (id, view) in workspace.views where view.window === window {
                if view.bounds.contains(view.convert(event.locationInWindow, from: nil)) {
                    if id != state.pane.id || !state.pane.message.isEmpty { workspace.send(["focus", id]) }
                    break
                }
            }
            return false
        }
        // A chord that YAM started owns Option until release, including
        // the first key-up after the destination takes keyboard focus.
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if tabChord && !mods.contains(.option) {
            tabChord = false
            workspace.modifier = mods
            if event.type == .flagsChanged { return true }
        }
        if tabChord && mods == .option {
            if event.type == .flagsChanged { return true }
            if let number = Int(event.charactersIgnoringModifiers ?? ""), (1...9).contains(number) {
                if event.type == .keyDown && !event.isARepeat && number <= state.space.tabs.count {
                    switchTo(state.space.tabs[number - 1].selected)
                }
                return true
            }
        }
        if pendingFocus != nil && (event.type == .keyDown || event.type == .keyUp) {
            if bufferedKeys.count < 32 { bufferedKeys.append(event) }
            return true
        }
        // Leave a route back to the desktop even when an attached app
        // owns the usual shortcuts. Never put just its source in full screen.
        if event.type != .flagsChanged, mods == [.control, .command], event.charactersIgnoringModifiers?.lowercased() == "f" {
            if event.type == .keyDown && !event.isARepeat { window.toggleFullScreen(nil) }
            return true
        }
        if let embedded = window.firstResponder as? EmbeddedWindow, embedded.intercept(event) {
            // A modifier pressed in YAM may be released inside an app.
            if event.type == .flagsChanged && !workspace.modifier.isEmpty { workspace.modifier = [] }
            return true
        }
        if event.type == .keyUp { return false }
        if event.type == .flagsChanged {
            workspace.modifier = mods
            return false
        }
        if state.pane.type == "editor" { workspace.reconcileEditorFocus(in: window) }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if let model = workspace.editors[state.pane.id], model.wantsTree,
           mods.isSubset(of: [.shift]), !(window.firstResponder is TreeKeyView) {
            if event.keyCode == 53 {
                model.treeKeys.removeAll()
                model.wantsTree = false
                model.focusEditor()
            } else if model.treeKeys.count < 20 { model.treeKeys.append(event) }
            return true
        }
        if key == "k", mods == [.command, .option], state.pane.type == "editor" {
            workspace.editorShortcuts = true
            return true
        }
        if key == "n", mods == .control, state.pane.type == "editor" {
            workspace.toggleTreeFocus(state.pane)
            return true
        }
        if state.pane.type == "selector", mods.isEmpty, !(window.firstResponder is NSTextView),
           workspace.handlePanelKey(key, code: event.keyCode, in: state.pane) { return true }
        if let editor = window.firstResponder as? CodeTextView, let model = editor.model {
            if mods == [.control, .command] {
                if event.keyCode == 123 { model.navigate(.back); return true }
                if event.keyCode == 124 { model.navigate(.forward); return true }
                if key == "b" { model.run(.implementation); return true }
                if key == "t" { model.run(.typeDefinition); return true }
                if key == "p" { model.run(.signatureHelp); return true }
            }
            if key == "b", mods == .command { model.run(.definition); return true }
            if event.keyCode == 98, mods == .option { model.run(.references); return true }
            if event.keyCode == 49, mods == .control { model.run(.completion); return true }
            if key == "j", mods == .control { model.run(.hover); return true }
        }
        if key == "z", let editor = window.firstResponder as? CodeTextView,
           mods == .command || mods == [.command, .shift] {
            editor.breakUndoCoalescing()
            if mods.contains(.shift) { editor.undoManager?.redo() }
            else { editor.undoManager?.undo() }
            return true
        }
        if let number = Int(key), (1...9).contains(number) {
            if mods == .command, number <= state.spaces.count {
                switchTo(state.spaces[number - 1].selected.selected)
                return true
            }
            if mods == .option, number <= state.space.tabs.count {
                tabChord = true
                switchTo(state.space.tabs[number - 1].selected)
                return true
            }
        }
        guard mods.contains(.command), !mods.contains(.control) else { return false }
        if mods == [.command, .shift] {
            if key == "r" { workspace.rename(state.space.id, state.space.name); return true }
            if key == "w" { workspace.close(state.space.id); return true }
        }
        if ["n", "t", "d"].contains(key) {
            let operation = key == "n" ? "space" : key == "t" ? "tab" : mods.contains(.shift) ? "down" : "split"
            if mods.contains(.option) { workspace.chooser = operation }
            else { createPanel(operation, from: state.pane.id) }
            return true
        }
        if mods == [.command, .shift], ["b", "e", "g"].contains(key) {
            if event.isARepeat { return true }
            if state.pane.isTerminal || state.pane.type == "selector" {
                workspace.selectPanel(key == "b" ? .browser : key == "e" ? .editor : .review, in: state.pane)
                return true
            }
            if key == "b" { workspace.send(["--from", state.pane.id, "tab", "browser"]); return true }
            if key == "e" { workspace.toggleFiles(for: state.pane.type == "editor" ? state.pane : nil) } else { workspace.openReview() }
            return true
        }
        if mods == [.command, .shift], key == "o" || key == "f" {
            workspace.projectSearch = key == "o" ? .file : .text
            return true
        }
        if key == "b", mods == [.command, .option] {
            workspace.toggleSpaces()
            return true
        }
        guard mods == .command else { return false }
        switch key {
        case "l" where workspace.views[state.pane.id] is BrowserView:
            (workspace.views[state.pane.id] as? BrowserView)?.selectAddress()
        case "s" where workspace.editors[state.pane.id] != nil: workspace.editors[state.pane.id]?.save()
        case "f" where workspace.editors[state.pane.id] != nil: workspace.editors[state.pane.id]?.find()
        case "b": workspace.toggleSpaces()
        case "p": workspace.searching = true
        case "[": workspace.nextPane(-1)
        case "]": workspace.nextPane(1)
        case "w": workspace.close(state.pane.id)
        case "\r":
            if state.pane.type == "review", window.firstResponder is NSTextView { return false }
            guard state.tab.root.children != nil else { return false }
            workspace.zoom = workspace.zoom == nil ? state.pane.id : nil
        default: return false
        }
        return true
    }

    @objc private func settings() { workspace.showSettings(.general) }

    private func setupMenus() {
        let bar = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let submenu = NSMenu(title: title)
            item.submenu = submenu
            bar.addItem(item)
            return submenu
        }
        let app = menu("YAM")
        app.addItem(withTitle: "About YAM", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        #if canImport(Sparkle)
        Updates.addMenuItem(to: app)
        #endif
        app.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ",").target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide YAM", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit YAM", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = menu("Edit")
        for (name, action, key) in [("Undo", "undo:", "z"), ("Redo", "redo:", "Z"), ("Cut", "cut:", "x"),
                                    ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] {
            edit.addItem(withTitle: name, action: Selector(action), keyEquivalent: key)
        }
        let windows = menu("Window")
        windows.addItem(withTitle: "Minimize", action: #selector(NSWindow.miniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "Zoom", action: #selector(NSWindow.zoom(_:)), keyEquivalent: "")
        let screen = windows.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        screen.keyEquivalentModifierMask = [.control, .command]
        NSApp.windowsMenu = windows
        NSApp.mainMenu = bar
    }
}

guard CommandLine.arguments.dropFirst().first != "serve" else { exit(64) }
let resources = Bundle.main.resourceURL!
setenv("GHOSTTY_RESOURCES_DIR", resources.appendingPathComponent("ghostty").path, 1)
setenv("TERMINFO_DIRS", resources.appendingPathComponent("terminfo").path + ":/usr/share/terminfo", 1)
let inheritedPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
setenv("PATH", Paths.executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:" + NSHomeDirectory() + "/.local/bin:" + NSHomeDirectory() + "/.cargo/bin:" + inheritedPath, 1)
guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else { exit(1) }
let app = NSApplication.shared
let delegate = Application()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
