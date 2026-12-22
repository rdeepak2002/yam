import AppKit
import GhosttyKit

@main
struct TerminalLinkIntegration {
    @MainActor static func main() throws {
        let resources = Bundle.main.resourceURL!
        setenv("GHOSTTY_RESOURCES_DIR", resources.appendingPathComponent("ghostty").path, 1)
        setenv("TERMINFO_DIRS", resources.appendingPathComponent("terminfo").path + ":/usr/share/terminfo", 1)
        precondition(ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS)
        NSApplication.shared.setActivationPolicy(.prohibited)
        let args = CommandLine.arguments
        let node = try JSONDecoder().decode(Node.self, from: JSONEncoder().encode(["id": args[1]]))
        let workspace = Workspace()
        var opened = [String]()
        let view = TerminalView(node, workspace: workspace) { opened.append($0.absoluteString); return true }
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        let deadline = Date(timeIntervalSinceNow: 15)
        while view.visibleText()?.contains("links_ready") != true {
            precondition(Date() < deadline, "Terminal fixture did not appear")
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        }

        func click(_ row: Int, expecting expected: String? = nil, down: NSEvent.ModifierFlags = .command,
                   up: NSEvent.ModifierFlags? = nil, drag: Bool = false) {
            // Shipped 13 pt font, 10 pt inset. Click inside the first word.
            func event(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags, x: CGFloat = 45) -> NSEvent {
                let point = NSPoint(x: x, y: view.bounds.height - 18 - CGFloat(row * 17))
                return NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            view.mouseMoved(with: event(.mouseMoved, flags: []))
            view.mouseDown(with: event(.leftMouseDown, flags: down))
            if drag { view.mouseDragged(with: event(.leftMouseDragged, flags: down, x: 90)) }
            view.mouseUp(with: event(.leftMouseUp, flags: up ?? down, x: drag ? 90 : 45))
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
            precondition(opened == [expected].compactMap { $0 }, "Unexpected opens on row \(row): \(opened)")
            opened.removeAll()
        }

        for captures in [true, false] {
            view.programCapturesMouse = captures
            click(0, expecting: args[2])
            click(1, expecting: args[3])
            click(1, expecting: args[3]) // same cell without pointer motion
            click(2)
            precondition(workspace.error != nil, "Unsafe scheme was not rejected")
            workspace.error = nil
            click(3, expecting: args[4])
            click(4, expecting: args[4]) // second visual row of the same URL
            click(0, down: [])
            click(0, down: .shift)
            click(0, up: [])
            click(0, up: [.shift, .command])
            click(0, down: [], up: .command)
            click(0, drag: true)
        }
    }
}
