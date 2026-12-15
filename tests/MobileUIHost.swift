import AppKit

/// Only synthetic panels. Use the Mac's real transport and reply budget.
@main @MainActor
struct MobileUIHost {
    static func frame(_ color: NSColor) throws -> Data {
        let size = NSSize(width: 960, height: 300)
        let image = NSImage(size: size, flipped: false) { bounds in
            color.setFill()
            bounds.fill()
            return true
        }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [:]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return jpeg
    }

    static func main() async throws {
        let path = URL(fileURLWithPath: CommandLine.arguments[1])
        let receipt = URL(fileURLWithPath: CommandLine.arguments[2])
        let images = try ["terminal": frame(.orange), "web": frame(.blue)]
        // Start at row 100. The initial list alone exceeds the wire limit.
        let title = String(repeating: "Background task ", count: 180)
        let background = (0..<99).map {
            SharedPane(id: "p\($0)", space: "Lesson", name: "Test \($0) \(title)",
                       machine: $0 == 0 ? "builder" : "local", phase: "ready", agent: nil, alert: nil, input: false)
        }
        let message = (1...40).map {
            "Check \($0) of 40. Verify both peaks before changing the limiter threshold.\n"
        }.joined() + "End of review"
        var native = false, plain = false
        let panes = background + [
            SharedPane(id: "terminal", space: "Studio", name: "✳\u{fe0f} Claude Code",
                       machine: "local", phase: "ready", agent: "Claude Code", alert: message,
                       input: true, symbol: "terminal", activity: "Needs action", extendedKeys: true),
            SharedPane(id: "web", space: "Studio", name: "Mix preview", machine: "local",
                       phase: "ready", agent: nil, alert: nil, input: false, symbol: "globe", content: .preview)
        ]
        let server = MobileServer()
        server.start(address: "127.0.0.1") { request in
            var rows = panes
            if native {
                rows[0].panelKinds = [.shell, .editor]
                rows[99].scrollback = true
                rows[99].filesAllowed = true
                rows[99].panelKinds = [.shell, .browser, .editor]
                rows[99].closeAllowed = true
            }
            var reply = MobileReply(panes: rows, pane: request.pane)
            if native { reply.localKinds = rows[99].panelKinds }
            if request.action == .open {
                let record = [request.pane, request.destination, request.kind?.rawValue, request.placement?.rawValue]
                let data = Data(record.map { $0 ?? "-" }.joined(separator: "\n").utf8)
                try? data.write(to: receipt.appendingPathExtension("open"), options: .atomic)
                return reply
            }
            if plain && !native && request.pane == "terminal" && request.action == .refresh {
                // A pre-scrollback Mac falls back to visible text if the
                // terminal image is unavailable. Exercise the same split pane.
                let line = "  " + String(repeating: "─", count: 78) + "  "
                let oldHeader = "╭─── Claude Code v2.0.72 ───╮\n│ Welcome back! │ Recent activity │\n│ * ▐▛███▜▌ * │ No recent activity │\n╰───────────────────────────╯\n"
                reply.output = oldHeader + "※ recap: The sample project is open beside the browser and\n  has a new model. Save with\n  Cmd+S. Change the preview in\n  /config.\n\n    let y = 42\n\(line)\n❯\n\(line)\n  ▶▶ auto mode on"
                return reply
            }
            if native && request.pane == "terminal" && request.renderTerminal == false {
                let history = (1...65).map { "  Build step \($0)\n" }.joined()
                let line = String(repeating: "─", count: 162)
                let welcome = """
                \u{1b}[38;2;210;97;50m╭─── Claude Code v2.0.72 \(line)╮
                │      Welcome back!       │ Tips for getting started │
                │        * ▐▛███▜▌ *       │ Ask about this folder. │
                │         ▘▘ ▝▝           │ Recent activity │
                │         ~/Orbit          │ No recent activity │
                ╰\(line)╯\u{1b}[0m
                """
                let intro = MobileTerminalText.prepare(welcome, agent: rows[99].agent)
                reply.output = history + intro + "\n\n" +
                    "❯ Make the beams hot pink.\n\n● The new ship is ready. I checked the collision tests and\n  updated the beam color in the browser.\n" +
                    "\u{1b}[32m✓ All checks passed\u{1b}[0m\n\(line)\n❯\n\(line)\n\n\n"
                return reply
            }
            if request.action == .submit, let target = request.pane, let text = request.text {
                if text == "Show history" {
                    plain = true
                    return reply
                }
                do {
                    let record = Data("\(target)\n\(text)\n".utf8)
                    try record.write(to: receipt, options: .atomic)
                    native = true
                } catch {
                    reply.error = "Couldn't record the test message."
                }
            }
            if let id = request.pane { reply.setPreview(images[id], for: request) }
            return reply
        }
        defer { server.stop() }
        for _ in 0..<200 where server.invitation == nil && server.error == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let invitation = server.invitation else { throw LinkError.disconnected }
        try invitation.code.write(to: path, atomically: true, encoding: .utf8)
        try await Task.sleep(for: .seconds(480))
    }
}
