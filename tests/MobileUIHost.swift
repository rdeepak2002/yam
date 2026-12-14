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
        let images = try ["terminal": frame(.orange), "web": frame(.blue)]
        // Start at row 100. The initial list alone exceeds the wire limit.
        let title = String(repeating: "Background task ", count: 180)
        let background = (0..<99).map {
            SharedPane(id: "p\($0)", space: "Lesson", name: "Test \($0) \(title)",
                       machine: "local", phase: "ready", agent: nil, alert: nil, input: false)
        }
        let message = (1...40).map {
            "Check \($0) of 40. Verify both peaks before changing the limiter threshold.\n"
        }.joined() + "End of review"
        let panes = background + [
            SharedPane(id: "terminal", space: "Studio", name: "✳\u{fe0f} Claude Code",
                       machine: "local", phase: "ready", agent: "Claude Code", alert: message,
                       input: true, symbol: "terminal", activity: "Needs action", extendedKeys: true),
            SharedPane(id: "web", space: "Studio", name: "Mix preview", machine: "local",
                       phase: "ready", agent: nil, alert: nil, input: false, symbol: "globe", content: .preview)
        ]
        let server = MobileServer()
        server.start(address: "127.0.0.1") { request in
            var reply = MobileReply(panes: panes, pane: request.pane)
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
