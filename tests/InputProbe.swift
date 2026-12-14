// Disposable manual integration target. Attach the window from YAM, click each
// quadrant, drag the crosshair and press A. Content never leaves this process.
import AppKit

final class Probe: NSView {
    var point = NSPoint(x: 220, y: 220)
    var status = "Drag the circle"
    var key = false
    var presses = 0
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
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
    override func rightMouseDown(with event: NSEvent) { status = "Context menu"; needsDisplay = true }
    override func scrollWheel(with event: NSEvent) { status = "Scroll \(event.scrollingDeltaY)"; needsDisplay = true }
    override func keyDown(with event: NSEvent) { if event.keyCode == 0 { key.toggle(); needsDisplay = true } }
}
let app = NSApplication.shared
app.setActivationPolicy(.regular)
// The single-window test deliberately omits the minimize button. The twins
// exercise per-window behavior when hiding the entire app would hide a sibling.
let overlap = CommandLine.arguments.contains("--overlap")
let twins = overlap || CommandLine.arguments.contains("--twins")
let windows = (0..<(twins ? 2 : 1)).map { index in
    var style: NSWindow.StyleMask = [.titled, .closable, .resizable]
    if twins { style.insert(.miniaturizable) }
    let view = Probe()
    view.key = index == 1
    if CommandLine.arguments.contains("--fixed") { style.remove(.resizable) }
    let win = NSWindow(contentRect: .init(x: 120 + (overlap ? 0 : 640 * index), y: 110, width: 600, height: 400),
                       styleMask: style, backing: .buffered, defer: false)
    win.title = "YAM input test"
    win.contentView = view
    win.makeFirstResponder(view)
    win.makeKeyAndOrderFront(nil)
    print("WINDOW", win.windowNumber, getpid())
    fflush(nil)
    return win
}
let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged,
    .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
    .scrollWheel, .keyDown, .keyUp, .flagsChanged]) { e in
    (e.window?.contentView as? Probe)?.record(e)
    return e
}
app.run()
