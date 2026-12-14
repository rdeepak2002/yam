import Foundation

@main @MainActor
struct LinkTests {
    static func main() async throws {
        let server = MobileServer()
        var requests = 0
        server.start(address: "127.0.0.1") { request in
            requests += 1
            return MobileReply(pane: request.pane, output: request.text)
        }
        for _ in 0..<100 where server.invitation == nil && server.error == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        guard let invitation = server.invitation else { fatalError(server.error ?? "Listener never became ready") }
        defer { server.stop() }
        precondition(Pairing(code: invitation.code)?.secret == invitation.secret)
        precondition(Pairing(code: "YAM1:localhost:0:dummy") == nil)
        let other = Pairing(address: invitation.address, port: invitation.port, secret: Pairing.newSecret())
        let unauthorized = MobileLink(other.connect())
        do {
            try await unauthorized.start()
            fatalError("Accepted an unpaired client")
        } catch { unauthorized.close() }
        let message = String(repeating: "🎹", count: 10_000)
        for _ in 0..<2 {
            let link = MobileLink(invitation.connect())
            defer { link.close() }
            try await link.start()
            try await link.send(MobileRequest(action: .refresh, pane: "studio", text: message))
            let result = try await link.receive(MobileReply.self)
            precondition(result.pane == "studio" && result.output == message)
        }
        precondition(requests == 2)
        let live = MobileLink(invitation.connect())
        try await live.start()
        server.stop()
        do {
            try await live.send(MobileRequest(action: .enter))
            _ = try await live.receive(MobileReply.self)
            fatalError("Revoked link accepted a command")
        } catch { live.close() }
        precondition(requests == 2 && server.paired == 0)
        print("Mobile TLS pairing, wrong-key rejection, framing, reconnect and revocation passed.")
    }
}
