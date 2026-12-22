import AppKit
import CoreImage
import IOSurface
@preconcurrency import GhosttyKit

@MainActor
final class TerminalEngine {
    static let shared = TerminalEngine()
    let app: ghostty_app_t
    private(set) var mouseReporting = true
    private func readOptions(_ config: ghostty_config_t) {
        let key = "mouse-reporting"
        _ = ghostty_config_get(config, &mouseReporting, key, UInt(key.utf8.count))
    }

    private static func configuration() -> ghostty_config_t {
        let config = ghostty_config_new()!
        let path = Bundle.main.path(forResource: "terminal", ofType: "conf")!
        ghostty_config_load_file(config, path)
        // GhosttyKit accepts configuration files. Only write generated hex
        // colors and always load the user's explicit choices last.
        let palette = Paths.root.appendingPathComponent("palette.generated.conf")
        do {
            let theme = ThemeStore.shared
            var configText = theme.palette.terminal
            configText += "background-opacity = \(theme.opacity)\n"
            if let font = theme.monospace { configText += "font-family = \(font)\n" }
            try configText.write(to: palette, atomically: true, encoding: .utf8)
            ghostty_config_load_file(config, palette.path)
        } catch { NSLog("YAM could not write terminal colors. Using defaults.") }
        let userPath = Paths.root.appendingPathComponent("terminal.conf").path
        if FileManager.default.fileExists(atPath: userPath) {
            ghostty_config_load_file(config, userPath)
        }
        ghostty_config_finalize(config)
        return config
    }

    func reload() {
        let config = Self.configuration()
        defer { ghostty_config_free(config) }
        readOptions(config)
        ghostty_app_update_config(app, config)
        ghostty_app_set_color_scheme(app, ThemeStore.shared.dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    private init() {
        let config = Self.configuration()
        defer { ghostty_config_free(config) }
        var runtime = ghostty_runtime_config_s()
        runtime.wakeup_cb = { _ in
            DispatchQueue.main.async { ghostty_app_tick(TerminalEngine.shared.app) }
        }
        runtime.action_cb = { _, target, action in
            guard target.tag == GHOSTTY_TARGET_SURFACE,
                  let surface = target.target.surface,
                  let pointer = ghostty_surface_userdata(surface) else { return false }
            let view = Unmanaged<TerminalView>.fromOpaque(pointer).takeUnretainedValue()
            switch action.tag {
            case GHOSTTY_ACTION_SET_TITLE, GHOSTTY_ACTION_SET_TAB_TITLE:
                if let value = action.action.set_title.title {
                    let text = String(cString: value)
                    DispatchQueue.main.async { [weak view] in view?.event("title", text) }
                }
            case GHOSTTY_ACTION_DESKTOP_NOTIFICATION:
                let note = action.action.desktop_notification
                let text = (note.body ?? note.title).map { String(cString: $0) } ?? "Needs attention"
                DispatchQueue.main.async { [weak view] in view?.event("notify", text) }
            case GHOSTTY_ACTION_OPEN_URL:
                let link = action.action.open_url
                // Let Ghostty handle its own text and HTML exports.
                guard link.kind == GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN ||
                      link.kind == GHOSTTY_ACTION_OPEN_URL_KIND_OSC8 else { return false }
                if let raw = link.url, link.len <= 65_536,
                   let text = String(bytes: UnsafeRawBufferPointer(start: raw, count: Int(link.len)), encoding: .utf8) {
                    DispatchQueue.main.async { [weak view] in view?.openLink(text) }
                }
            case GHOSTTY_ACTION_RING_BELL:
                DispatchQueue.main.async { [weak view] in view?.event("notify", "Terminal bell") }
            case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
                DispatchQueue.main.async { [weak view] in view?.didExit() }
            default: return false
            }
            return true
        }
        runtime.read_clipboard_cb = { _, _, _, _, _, _ in GHOSTTY_CLIPBOARD_READ_UNAVAILABLE }
        runtime.confirm_read_clipboard_cb = { userdata, _, state, _ in
            guard let userdata else { return }
            let terminal = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
            if let surface = terminal.surface { ghostty_surface_deny_clipboard_request(surface, state) }
        }
        runtime.write_clipboard_cb = { _, _, content, count, confirm in
            guard !confirm, let content else { return }
            for item in UnsafeBufferPointer(start: content, count: count) {
                guard let mime = item.mime, String(cString: mime).hasPrefix("text/plain"), let data = item.data else { continue }
                let text = String(decoding: UnsafeRawBufferPointer(start: data, count: item.len), as: UTF8.self)
                DispatchQueue.main.async {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                return
            }
        }
        runtime.close_surface_cb = { userdata, _ in
            guard let userdata else { return }
            let view = Unmanaged<TerminalView>.fromOpaque(userdata).takeUnretainedValue()
            DispatchQueue.main.async { [weak view] in view?.didExit() }
        }
        guard let app = ghostty_app_new(&runtime, config) else { fatalError("Ghostty initialization failed") }
        self.app = app
        readOptions(config)
        ghostty_app_set_color_scheme(app, ThemeStore.shared.dark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }
}

@MainActor
final class TerminalView: NSView {
    static let exitMessage = "Session ended. Press Return to reconnect."
    nonisolated(unsafe) fileprivate var surface: ghostty_surface_t?
    private let id: String
    private let openWebLink: (URL) -> Bool
    private weak var workspace: Workspace?
    private var tracking: NSTrackingArea?
    private var ended = false
    var programCapturesMouse = false
    private var selecting = false
    private var linkClick = false
    private var mobileRefresh: Task<Void, Never>?
    private var transferring = false
    private var deliveredDrag: Int?

    init(_ pane: Node, workspace: Workspace, openWebLink: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) {
        self.openWebLink = openWebLink
        self.id = pane.id
        self.workspace = workspace
        super.init(frame: NSRect(x: 0, y: 0, width: 780, height: 490))
        registerForDraggedTypes(TerminalImages.dragTypes)
        start()
    }
    required init?(coder: NSCoder) { nil }

    private func start() {
        var config = ghostty_surface_config_new()
        let opaque = Unmanaged.passUnretained(self).toOpaque()
        config.userdata = opaque
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform.macos.nsview = opaque
        config.scale_factor = Double(window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        config.wait_after_command = true
        let escaped = Paths.executable.path.replacingOccurrences(of: "'", with: "'\\''")
        let command = "'\(escaped)' attach \(id)"
        surface = command.withCString { raw in
            config.command = raw
            return ghostty_surface_new(TerminalEngine.shared.app, &config)
        }
        if surface == nil { workspace?.error = "Could not initialize the terminal" }
        if let surface {
            // Ghostty starts focused even when restoring a background split.
            setFocused(window?.isKeyWindow == true && window?.firstResponder === self)
            ghostty_surface_set_occlusion(surface, window != nil)
        }
        updateSize()
    }

    deinit { if let surface { ghostty_surface_free(surface) } }

    private var codexNeedsInput = false
    private var lastAgentCaption: String?

    func promoteCaption(_ caption: String) {
        guard let agent = workspace?.agents[id], let pane = workspace?.state?.panes.first(where: { $0.id == id }) else { return }
        let progress = CharacterSet(charactersIn: Unicode.Scalar(0x2800)!...Unicode.Scalar(0x28ff)!)
        var title = caption.trimmingCharacters(in: progress.union(.whitespacesAndNewlines))
        if agent == "Codex" {
            // Recent Codex versions animate the first field while waiting
            // for approval. Read the terminal title, never scrape the prompt.
            let fields = title.components(separatedBy: " | ")
            let status = fields.first ?? title
            let waiting = status.hasSuffix("Action Required")
            let request = "Codex needs your input"
            if waiting != codexNeedsInput {
                codexNeedsInput = waiting
                if waiting { event("notify", request) }
                else if pane.message == request { workspace?.send(["--from", id, "clear", "--if-message", request]) }
            }
            if waiting || status.hasPrefix("[") {
                guard fields.count >= 3 else { return }
                title = fields[1]
            } else { title = status }
        }
        if agent == "Claude Code" {
            title = title.trimmingCharacters(in: CharacterSet(charactersIn: "✳✻✽✶✢✱⠂⠐⠈⠁ "))
        }
        let folder = (pane.directory as NSString).lastPathComponent
        guard !title.isEmpty, ![agent, pane.type.capitalized, folder, "Terminal", "π - " + folder].contains(title),
              title != pane.label && title != lastAgentCaption else { return }
        lastAgentCaption = title
        workspace?.send(["--from", id, "title", "--", String(title.prefix(160))])
    }

    func event(_ name: String, _ text: String) {
        guard workspace?.views[id] === self else { return }
        if name == "title" && (text.isEmpty || text == ProcessInfo.processInfo.hostName || text.hasSuffix(".local")) { return }
        if name == "title", text.hasPrefix("ip-"), text.dropFirst(3).allSatisfy({ $0.isNumber || $0 == "-" }) { return }
        if name == "title", workspace?.agents[id] != nil {
            promoteCaption(text)
            return
        }
        let event = name == "title" ? "caption" : name
        workspace?.send(["--from", id, event, "--", String(text.prefix(200))])
    }

    func didExit() {
        guard !ended else { return }
        ended = true
        event("notify", Self.exitMessage)
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    func setFocused(_ focused: Bool) {
        if let surface { ghostty_surface_set_focus(surface, focused) }
    }
    override func becomeFirstResponder() -> Bool {
        setFocused(window?.isKeyWindow == true)
        if workspace?.state?.pane.id != id { workspace?.send(["focus", id]) }
        return true
    }
    override func resignFirstResponder() -> Bool {
        setFocused(false)
        return true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let surface else { return }
        setFocused(window?.isKeyWindow == true && window?.firstResponder === self)
        ghostty_surface_set_occlusion(surface, window != nil)
        updateSize()
        if window != nil {
            ghostty_surface_refresh(surface)
            if workspace?.state?.pane.id == id { workspace?.focusView(id) }
        }
    }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); updateSize() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); updateSize() }
    private func updateSize() {
        guard let surface, bounds.width > 2, bounds.height > 2 else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        ghostty_surface_set_content_scale(surface, scale, scale)
        ghostty_surface_set_size(surface, UInt32(bounds.width * scale), UInt32(bounds.height * scale))
    }

    private func modifiers(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var value: UInt32 = 0
        if flags.contains(.shift) { value |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { value |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { value |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { value |= GHOSTTY_MODS_SUPER.rawValue }
        return ghostty_input_mods_e(rawValue: value)
    }
    private func key(_ event: NSEvent, _ action: ghostty_input_action_e) {
        guard let surface else { return }
        var input = ghostty_input_key_s()
        input.action = action
        input.mods = modifiers(event.modifierFlags)
        input.consumed_mods = modifiers(event.modifierFlags.intersection([.shift, .option]))
        input.keycode = UInt32(event.keyCode)
        input.unshifted_codepoint = event.characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        let text = event.characters ?? ""
        if let scalar = text.unicodeScalars.first, scalar.value >= 32,
           scalar.value != 127, !(0xF700...0xF8FF).contains(scalar.value), action != GHOSTTY_ACTION_RELEASE {
            text.withCString {
                input.text = $0
                _ = ghostty_surface_key(surface, input)
            }
        } else {
            _ = ghostty_surface_key(surface, input)
        }
    }
    override func keyDown(with event: NSEvent) {
        // A slow upload must not submit the unfinished prompt without its image.
        if transferring && (event.keyCode == 36 || event.keyCode == 76) {
            NSSound.beep()
            return
        }
        if workspace?.state?.attention.contains(where: { $0.id == id }) == true {
            workspace?.send(["--from", id, "clear"])
        }
        if event.keyCode == 36, let current = surface, ended || ghostty_surface_process_exited(current) {
            surface = nil
            ghostty_surface_free(current)
            ended = false
            start()
            _ = becomeFirstResponder()
            return
        }
        key(event, event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS)
    }
    override func keyUp(with event: NSEvent) { key(event, GHOSTTY_ACTION_RELEASE) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command) else { return false }
        switch event.charactersIgnoringModifiers {
        case "c": copy(nil)
        case "v": paste(nil)
        case "a": binding("select_all")
        case "+", "=": binding("increase_font_size:1")
        case "-": binding("decrease_font_size:1")
        case "0": binding("reset_font_size")
        default: return false
        }
        return true
    }
    private func binding(_ action: String) {
        if let surface { _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count)) }
    }
    @objc func copy(_ sender: Any?) { binding("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) {
        let board = NSPasteboard.general
        if board.availableType(from: [.fileURL] + TerminalImages.formats) != nil && acceptAttachments(board) { return }
        if let surface, let text = board.string(forType: .string) {
            ghostty_surface_paste_text(surface, text, UInt(text.utf8.count))
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if let accept = workspace?.windowDrop.finder(sender) { return accept ? .copy : [] }
        guard !ended, !transferring, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: TerminalImages.dragTypes) != nil else { return [] }
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        workspace?.windowDrop.exitFinder()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let accepted = workspace?.windowDrop.finder(sender, perform: true) { return accepted }
        let board = sender.draggingPasteboard
        if board.name == .drag {
            if deliveredDrag == board.changeCount { return true }
            deliveredDrag = board.changeCount
        }
        if !acceptAttachments(board) {
            guard !ended, let surface, let text = board.string(forType: .string), !text.isEmpty else { return false }
            ghostty_surface_paste_text(surface, text, UInt(text.utf8.count))
        }
        window?.makeFirstResponder(self)
        return true
    }

    func acceptChromeDrag(since initial: Int) {
        // Chrome receives the forwarded drag asynchronously. During quick
        // gestures its pasteboard may not exist until just after mouse-up.
        guard let window else { return }
        Task { [weak self, weak window] in
            let board = NSPasteboard(name: .drag)
            for _ in 0..<16 {
                guard let self, let window, self.window === window, !isHiddenOrHasHiddenAncestor,
                      !ended, !transferring, NSEvent.pressedMouseButtons == 0 else { return }
                let count = board.changeCount
                if count != initial {
                    guard deliveredDrag != count,
                          let bytes = TerminalImages.chromeImage(board, since: initial) else { return }
                    deliveredDrag = count
                    if acceptAttachments(board, image: bytes) { window.makeFirstResponder(self) }
                    return
                }
                do { try await Task.sleep(for: .milliseconds(15)) } catch { return }
            }
        }
    }

    private func acceptAttachments(_ board: NSPasteboard, image: Data? = nil) -> Bool {
        guard let workspace, let pane = workspace.state?.panes.first(where: { $0.id == id }),
              !ended, surface != nil, let connection = workspace.connections[id],
              ["ready", "controls"].contains(connection.phase) else {
            workspace?.error = "Wait for the terminal to connect, then try the paste again."
            return true
        }
        guard !transferring else {
            NSSound.beep()
            return true
        }
        do {
            let sources = try image.map { [TerminalImages.Source.bytes($0)] } ?? TerminalImages.sources(board)
            if !sources.isEmpty {
                deliver(sources, to: pane.machine, started: connection.started)
                return true
            }
            // macOS's floating screenshot thumbnail offers a promised file.
            guard let receivers = board.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
                  let receiver = receivers.first else { return false }
            guard receivers.count == 1, receiver.fileTypes.count == 1 else { throw TerminalImages.Issue.format }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            transferring = true
            let machine = pane.machine
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { [weak self] url, error in
                MainActor.assumeIsolated {
                    guard let self, error == nil, url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path else {
                        try? FileManager.default.removeItem(at: folder)
                        self?.transferring = false
                        self?.workspace?.error = "Couldn’t read the dropped file. Try copying it instead."
                        return
                    }
                    self.deliver([.file(url)], to: machine, started: connection.started, temporary: folder)
                }
            }
            return true
        } catch { workspace.error = error.localizedDescription; return true }
    }

    private func deliver(_ sources: [TerminalImages.Source], to host: String, started: Date, temporary: URL? = nil) {
        transferring = true
        let message = NSTextField(labelWithString: host == "local" ? "  Preparing files…  " : "  Sending to \(host)…  ")
        message.isBezeled = true
        message.bezelStyle = .roundedBezel
        message.sizeToFit()
        message.setFrameOrigin(NSPoint(x: 10, y: max(0, bounds.height - message.frame.height - 10)))
        message.autoresizingMask = [.minYMargin, .maxXMargin]
        addSubview(message)
        let pane = id, executable = Paths.executable
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try TerminalImages.deliver(sources, executable: executable, pane: pane, host: host) }
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            DispatchQueue.main.async { [weak self] in
                message.removeFromSuperview()
                guard let self else { return }
                self.transferring = false
                guard let workspace = self.workspace, workspace.views[pane] === self, !self.ended,
                      workspace.connections[pane]?.started == started,
                      let surface = self.surface, !ghostty_surface_process_exited(surface) else { return }
                switch result {
                case .success(let paths):
                    let text = paths + " "
                    ghostty_surface_paste_text(surface, text, UInt(text.utf8.count))
                case .failure(let error):
                    workspace.error = (error as? TerminalImages.Issue ?? .transfer).localizedDescription
                }
            }
        }
    }

    func visibleText(live: Bool = false) -> String? {
        guard let surface else { return nil }
        let area = ghostty_selection_s(
            top_left: .init(tag: live ? GHOSTTY_POINT_ACTIVE : GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: .init(tag: live ? GHOSTTY_POINT_ACTIVE : GHOSTTY_POINT_VIEWPORT, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, area, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let pointer = text.text else { return nil }
        let bytes = UnsafeRawBufferPointer(start: pointer, count: Int(text.text_len))
        return String(decoding: bytes.suffix(32_768), as: UTF8.self)
    }

    func sendLine(_ text: String) -> Bool {
        guard let surface, !ended, !text.isEmpty, text.utf8.count <= 4096,
              text.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        ghostty_surface_paste_text(surface, text, UInt(text.utf8.count))
        return true
    }

    // Ghostty hosts a Metal IOSurface on this view. Use only this panel's
    // backing layer, which preserves its glyphs, colors and cell geometry.
    func mobileImage() async -> CIImage? {
        guard let surface, !ended else { return nil }
        if window == nil {
            // Keep a hidden tab rendering while the phone is watching it.
            let initial = mobileRefresh == nil
            mobileRefresh?.cancel()
            ghostty_surface_set_occlusion(surface, true)
            ghostty_surface_refresh(surface)
            mobileRefresh = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self else { return }
                mobileRefresh = nil
                if window == nil, let current = self.surface { ghostty_surface_set_occlusion(current, false) }
            }
            if initial { try? await Task.sleep(for: .milliseconds(80)) }
        }
        guard self.surface == surface, let pixels = layer?.contents as? IOSurface else { return nil }
        return CIImage(ioSurface: IOSurfaceRef(pixels))
    }

    func sendKey(_ key: TerminalKey) {
        var flags: NSEvent.ModifierFlags = []
        if key.control { flags.insert(.control) }
        if key.shift { flags.insert(.shift) }
        if key.alt { flags.insert(.option) }
        let code: UInt32
        switch key.key {
        case .tab: code = 48
        case .left: code = 123
        case .right: code = 124
        case .up: code = 126
        case .down: code = 125
        case .escape: code = 53
        case .enter: code = 36
        case .backspace: code = 51
        case .delete: code = 117
        case .home: code = 115
        case .end: code = 119
        case .pageUp: code = 116
        case .pageDown: code = 121
        case .space: code = 49
        default:
            let letters: [UInt32] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46,
                                     45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
            guard let ascii = key.key.rawValue.utf8.first, (97...122).contains(ascii) else { return }
            code = letters[Int(ascii - 97)]
        }
        let letter = key.key == .space ? " " : key.key.rawValue
        sendKey(code, flags: flags, letter: letter.count == 1 ? letter : nil)
    }

    func sendKey(_ code: UInt32, flags: NSEvent.ModifierFlags = [], letter: String? = nil) {
        guard let surface, !ended else { return }
        var input = ghostty_input_key_s()
        input.keycode = code
        input.mods = modifiers(flags)
        input.unshifted_codepoint = letter?.unicodeScalars.first?.value ?? 0
        for action in [GHOSTTY_ACTION_PRESS, GHOSTTY_ACTION_RELEASE] {
            input.action = action
            if let letter, !flags.contains(.control), action == GHOSTTY_ACTION_PRESS {
                (flags.contains(.shift) ? letter.uppercased() : letter).withCString {
                    input.text = $0
                    _ = ghostty_surface_key(surface, input)
                    input.text = nil
                }
            } else {
                _ = ghostty_surface_key(surface, input)
            }
        }
    }

    fileprivate func openLink(_ text: String) {
        guard let workspace else { return }
        let pane = workspace.state?.panes.first { $0.id == id }
        switch TerminalLink(text, directory: pane?.directory ?? "") {
        case .web(let url):
            if !openWebLink(url) { workspace.error = "Could not open the link in your browser." }
        case .projectFile(let path):
            if let pane { workspace.openFile(ProjectKey(pane), FileItem(path: path), builtIn: true) }
        case nil:
            workspace.error = "Terminal links can open web pages and files inside this project."
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    private func commandOnly(_ flags: NSEvent.ModifierFlags) -> Bool {
        flags.intersection([.command, .control, .option, .shift]) == .command
    }

    private func move(_ event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        var flags = event.modifierFlags
        // Ghostty requires the Shift override for link hit testing under tmux
        // mouse tracking. Only apply it to position, never to a button or key.
        if (linkClick || event.type == .mouseMoved), commandOnly(flags),
           ghostty_surface_mouse_captured(surface) { flags.insert(.shift) }
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, modifiers(flags))
    }
    private func button(_ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e) {
        guard let surface else { return }
        if state == GHOSTTY_MOUSE_PRESS { window?.makeFirstResponder(self) }
        var flags = event.modifierFlags
        if button == GHOSTTY_MOUSE_LEFT, state == GHOSTTY_MOUSE_RELEASE,
           !linkClick || !commandOnly(flags) {
            // Do not turn a selection into an open if Command changed mid-gesture.
            flags.remove(.command)
        }
        move(event)
        _ = ghostty_surface_mouse_button(surface, state, button, modifiers(flags))
    }
    override func mouseMoved(with event: NSEvent) { move(event) }
    // tmux requests mouse tracking for scrollback even at a plain prompt.
    // Let Ghostty retain the selection there. Restore reporting after each
    // event so a missed mouse-up can never disable scrolling or TUI input.
    private func leftEvent(_ event: NSEvent, _ state: ghostty_input_mouse_state_e?) {
        let bypass = selecting && TerminalEngine.shared.mouseReporting
        if bypass { binding("toggle_mouse_reporting") }
        defer { if bypass { binding("toggle_mouse_reporting") } }
        if linkClick, state == GHOSTTY_MOUSE_PRESS, let surface {
            // Ghostty caches a stationary pointer even if Command changed. Invalidate
            // the cell before hit testing the press while reporting is suspended.
            ghostty_surface_mouse_pos(surface, -1, -1, modifiers([]))
        }
        if let state { button(event, state, GHOSTTY_MOUSE_LEFT) }
        else { move(event) }
    }
    override func mouseDown(with event: NSEvent) {
        linkClick = commandOnly(event.modifierFlags)
        selecting = linkClick || !programCapturesMouse || event.modifierFlags.contains(.shift)
        leftEvent(event, GHOSTTY_MOUSE_PRESS)
    }
    override func mouseDragged(with event: NSEvent) { leftEvent(event, nil) }
    override func mouseUp(with event: NSEvent) {
        leftEvent(event, GHOSTTY_MOUSE_RELEASE)
        selecting = false
        linkClick = false
    }
    override func rightMouseDown(with event: NSEvent) { button(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) }
    override func rightMouseUp(with event: NSEvent) { button(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) }
    override func otherMouseDown(with event: NSEvent) { button(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE) }
    override func otherMouseUp(with event: NSEvent) { button(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE) }
    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        move(event)
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX, event.scrollingDeltaY, event.hasPreciseScrollingDeltas ? 1 : 0)
    }
}
