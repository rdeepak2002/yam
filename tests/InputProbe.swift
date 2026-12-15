// Disposable manual integration target. Attach the window from YAM, click each
// quadrant, drag the crosshair and press A. Content never leaves this process.
import AppKit

final class Probe: NSView {
    let metering = CommandLine.arguments.contains("--meter")
    var point = NSPoint(x: 220, y: 220)
    var status = "Drag the circle"
    var key = false
    var presses = 0
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        if metering {
            (key ? NSColor.green : NSColor.magenta).setFill()
            CGRect(x: 0, y: bounds.midY - 16, width: bounds.width, height: 32).fill()
            print("DRAW", key ? 1 : 0, CACurrentMediaTime())
            fflush(nil)
            return
        }
        (key ? NSColor.systemGreen : NSColor.systemBlue).setFill()
        NSBezierPath(ovalIn: CGRect(x: point.x - 26, y: point.y - 26, width: 52, height: 52)).fill()
        status.draw(at: .init(x: 12, y: 15), withAttributes: [
            .font: NSFont.systemFont(ofSize: 20), .foregroundColor: NSColor.labelColor
        ])
    }

    func record(_ event: NSEvent) {
        let p = event.locationInWindow
        let mouse = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        let clicks = mouse ? " clicks \(event.clickCount)" : ""
        let message = "\(event.type.rawValue) \(Int(p.x)),\(Int(p.y)) \(String(describing: event.cgEvent?.location)) window \(event.windowNumber)\(clicks)"
        FileHandle.standardOutput.write(Data((message + "\n").utf8))
    }
    func input(_ event: NSEvent) {
        point = event.locationInWindow
        status = "\(presses) presses · (\(Int(point.x)), \(Int(point.y)))"
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) { presses += 1; input(event) }
    override func mouseDragged(with event: NSEvent) { input(event) }
    override func mouseUp(with event: NSEvent) { input(event) }
    override func rightMouseDown(with event: NSEvent) {
        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Circle Color", action: #selector(toggle), keyEquivalent: "").target = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
    @objc private func toggle() {
        key.toggle()
        status = key ? "Green" : "Blue"
        needsDisplay = true
        print("COLOR", status)
        fflush(nil)
    }
    override func scrollWheel(with event: NSEvent) { status = "Scroll \(event.scrollingDeltaY)"; needsDisplay = true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 0 { toggle() }
        if event.charactersIgnoringModifiers == "m" {
            window?.setFrame(alternateFrame, display: true)
        }
        guard event.charactersIgnoringModifiers == "s", let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Change circle color?"
        alert.informativeText = "This affects only the test window."
        alert.addButton(withTitle: "Change Color")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            print("DISMISSED", response.rawValue)
            fflush(nil)
            if response == .alertFirstButtonReturn { self?.toggle() }
        }
        print("SHEET", alert.window.windowNumber)
        fflush(nil)
    }
}
func reportFrame(_ window: NSWindow) {
    let rect = window.frame
    print("FRAME", window.windowNumber, rect.minX, rect.minY, rect.width, rect.height)
    fflush(nil)
}

final class ProbeDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let root = Bundle.main.object(forInfoDictionaryKey: "ProbeRoot") as? String,
              FileManager.default.fileExists(atPath: root + "/unsaved") else { return .terminateNow }
        FileManager.default.createFile(atPath: root + "/declined", contents: nil)
        return .terminateCancel
    }
}

// A background text view accepts regular keys even when Edit menu commands
// are ignored. Report the result of editing without printing typed text.
final class EditingProbe: NSTextView {
    override func didChangeText() {
        super.didChangeText()
        print("EDIT", string.count, string == "ab" ? "original" : "changed")
        fflush(nil)
    }
}

let delegate = ProbeDelegate()
let app = NSApplication.shared
app.delegate = delegate
app.setActivationPolicy(.regular)
let alternateFrame = CGRect(x: 144, y: 160, width: 510, height: 380)
// The single-window test deliberately omits the minimize button. The twins
// exercise per-window behavior when hiding the entire app would hide a sibling.
let overlap = CommandLine.arguments.contains("--overlap")
let twins = overlap || CommandLine.arguments.contains("--twins")
let editing = CommandLine.arguments.contains("--editing")
if editing {
    let menu = NSMenu()
    let edit = NSMenu(title: "Edit")
    let item = menu.addItem(withTitle: "Edit", action: nil, keyEquivalent: "")
    item.submenu = edit
    edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.addItem(withTitle: "Undo", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
    app.mainMenu = menu
}
let windows = (0..<(twins ? 2 : 1)).map { index in
    var style: NSWindow.StyleMask = [.titled, .closable, .resizable]
    if twins { style.insert(.miniaturizable) }
    let view: NSView
    if editing {
        let text = EditingProbe()
        text.isRichText = false
        text.allowsUndo = true
        text.font = NSFont.systemFont(ofSize: 22)
        view = text
    } else {
        let probe = Probe()
        probe.key = index == 1
        view = probe
    }
    if CommandLine.arguments.contains("--fixed") { style.remove(.resizable) }
    let win = NSWindow(contentRect: .init(x: 120 + (overlap ? 0 : 640 * index), y: 110, width: 600, height: 400),
                       styleMask: style, backing: .buffered, defer: false)
    win.title = "YAM input test"
    win.contentView = view
    for event in [NSWindow.didMoveNotification, NSWindow.didResizeNotification] {
        NotificationCenter.default.addObserver(forName: event, object: win, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            reportFrame(window)
        }
    }
    win.makeFirstResponder(view)
    if let root = Bundle.main.object(forInfoDictionaryKey: "ProbeRoot") as? String {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                               object: win, queue: .main) { note in
            guard let window = note.object as? NSWindow else { return }
            FileManager.default.createFile(atPath: root + "/closed-\(window.windowNumber)", contents: nil)
        }
    }
    win.makeKeyAndOrderFront(nil)
    reportFrame(win)
    print("WINDOW", win.windowNumber, getpid())
    fflush(nil)
    return win
}
// Let the fixture change its own bounds while there is no YAM process.
let move = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
signal(SIGUSR1, SIG_IGN)
move.setEventHandler { windows[0].setFrame(alternateFrame, display: true) }
move.resume()
let pulse = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
signal(SIGUSR2, SIG_IGN)
pulse.setEventHandler {
    guard let view = windows[0].contentView as? Probe, view.metering else { return }
    view.key.toggle()
    view.needsDisplay = true
}
pulse.resume()
let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
    .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    .scrollWheel, .keyDown, .keyUp, .flagsChanged]) { e in
    (e.window?.contentView as? Probe)?.record(e)
    return e
}
app.run()
