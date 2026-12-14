import Foundation
@preconcurrency import Network
import Observation

@MainActor @Observable
final class MobileServer {
    private var listener: NWListener?
    private var clients = [UUID: MobileLink]()
    private(set) var paired = 0
    private(set) var invitation: Pairing?
    private(set) var error: String?
    var running: Bool { listener != nil }

    func start(address: String, reply: @escaping @MainActor (MobileRequest) async -> MobileReply) {
        stop()
        error = nil
        let secret = Pairing.newSecret()
        let parameters = Pairing.parameters(secret: secret)
        parameters.requiredLocalEndpoint = .hostPort(host: .init(address), port: .any)
        do {
            let server = try NWListener(using: parameters)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        guard let port = server.port else { self.stop(); return }
                        self.invitation = Pairing(address: address, port: port.rawValue, secret: secret)
                    case .failed(let reason), .waiting(let reason):
                        self.error = reason.localizedDescription
                        self.stop()
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                Task { @MainActor in
                    guard let self, let server, self.listener === server, self.clients.count < 4
                    else { connection.cancel(); return }
                    await self.serve(MobileLink(connection), reply: reply)
                }
            }
            server.start(queue: .main)
        } catch { self.error = error.localizedDescription }
    }

    private func serve(_ link: MobileLink, reply: @MainActor (MobileRequest) async -> MobileReply) async {
        let id = UUID()
        clients[id] = link
        defer { clients[id] = nil; link.close() }
        do {
            try await link.start()
            guard clients[id] != nil else { return }
            paired += 1
            defer { if clients[id] != nil { paired -= 1 } }
            while clients[id] != nil {
                let timeout = link.deadline()
                defer { timeout.cancel() }
                let request = try await link.receive(MobileRequest.self)
                guard clients[id] != nil else { return }
                try await link.send(await reply(request))
            }
        } catch { /* A sleeping phone reconnects when it becomes active. */ }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        invitation = nil
        clients.values.forEach { $0.close() }
        clients.removeAll()
        paired = 0
    }
}
