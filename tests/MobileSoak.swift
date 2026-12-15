import Foundation
import Network

// Run against loopback only. Never read or replace the user's phone pairing.
@MainActor
private final class EphemeralStore: PairingStore {
    private var value: Pairing?
    func load() -> Pairing? { value }
    func save(_ pairing: Pairing) -> Bool { value = pairing; return true }
    func clear() -> Bool { value = nil; return true }
}

@main @MainActor
struct MobileSoak {
    private static var moving = false

    static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Mobile state timed out")
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    static func main() async throws {
        let rounds = Int(CommandLine.arguments.dropFirst().first ?? "1") ?? 0
        precondition(rounds > 0)
        let start = ContinuousClock.now
        let server = MobileServer()
        let client = MobileSession(credentials: EphemeralStore())
        let terminal = SharedPane(id: "one", space: "Lab", name: "Agent", machine: "local",
                                  phase: "ready", agent: "Codex", alert: "Task finished its turn",
                                  input: true, activity: "Done", panelKinds: [.shell], scrollback: true)
        let app = SharedPane(id: "two", space: "Lab", name: "App", machine: "builder",
                             phase: "ready", agent: nil, alert: nil, input: false,
                             content: .preview, panelKinds: [.shell])
        let image = Data(repeating: 91, count: 104 * 1024)
        var frames = 0, reused = 0, opens = 0, sent = 0
        server.start(address: "127.0.0.1") { request in
            var response = MobileReply(panes: [terminal, app], pane: request.pane, localKinds: [.shell])
            switch request.action {
            case .refresh:
                if request.pane == app.id {
                    var pixels = image
                    if moving { pixels[0] = UInt8(truncatingIfNeeded: frames) }
                    response.setPreview(pixels, for: request)
                    frames += 1
                    if response.previewUnchanged == true { reused += 1 }
                } else { response.output = "Agent turn \(sent)" }
            case .open:
                precondition(request.pane == terminal.id && request.destination == app.machine)
                precondition(request.kind == .shell && request.placement == .down)
                opens += 1
            case .submit:
                precondition(request.pane == terminal.id && request.text == "Turn \(sent + 1)")
                sent += 1
            default: fatalError("Unexpected action")
            }
            return response
        }
        try await wait { server.invitation != nil }
        guard let invitation = server.invitation else { fatalError() }
        client.pair(invitation.code)
        for round in 1...rounds {
            try await wait { client.connected && client.selected == terminal.id }
            precondition(client.panes[0].alert == nil)
            client.watch(app.id)
            moving = true
            let before = frames
            try await wait { frames >= before + 6 }
            precondition(!client.send(.open, to: terminal.id, kind: .shell, destination: "unshared"))
            precondition(client.send(.open, to: terminal.id, kind: .shell, placement: .down, destination: app.machine))
            try await wait { opens == round && !client.sending }
            precondition(client.send(.submit, to: terminal.id, text: "Turn \(round)"))
            try await wait { sent == round && !client.sending }
            moving = false
            let count = reused
            try await wait { reused > count && client.previews[app.id] == image }
            client.watch(nil)
            precondition(client.previews.isEmpty)
            client.suspend()
            try await wait { server.paired == 0 }
            precondition(client.panes.isEmpty && client.localKinds == nil && client.previews.isEmpty)
            if round == 1 || round % 10 == 0 || round == rounds {
                print("round=\(round) frames=\(frames) reused=\(reused) submitted=\(sent) opens=\(opens) elapsed=\(ContinuousClock.now - start)")
                fflush(nil)
            }
            if rounds > 1 {
                try await Task.sleep(until: start + .seconds(round * 10), clock: .continuous)
            }
            if round < rounds { client.reconnect() }
        }
        precondition(client.unpair())
        server.stop()
        print("Passed \(rounds) mobile rounds in", ContinuousClock.now - start)
    }
}
