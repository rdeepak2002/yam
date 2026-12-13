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
        status.draw(at: .init(x: 12, y: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 20)])
    }

    func record(_ event: NSEvent) {
        let p = event.locationInWindow
        let message = "\(event.type.rawValue) \(Int(p.x)),\(Int(p.y)) \(String(describing: event.cgEvent?.location)) window \(event.windowNumber)"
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
let view = Probe()
let win = NSWindow(contentRect: .init(x: 120, y: 110, width: 600, height: 400),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
win.title = "YAM input test"
win.contentView = view
win.makeFirstResponder(view)
win.makeKeyAndOrderFront(nil)
print("WINDOW", win.windowNumber, getpid())
fflush(nil)
let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.leftMouseUp,.leftMouseDragged,.scrollWheel,.keyDown,.rightMouseDown]) { e in
    view.record(e)
    return e
}
app.run()
