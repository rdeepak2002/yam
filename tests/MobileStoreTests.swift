import Foundation
import Network

#if !YAM_APP_STORE
#error("The store checks must exercise the LAN-only variant")
#endif

@MainActor
private final class MemoryStore: PairingStore {
    var pairing: Pairing?
    func load() -> Pairing? { pairing }
    func save(_ value: Pairing) -> Bool { pairing = value; return true }
    func clear() -> Bool { pairing = nil; return true }
}

@main @MainActor
struct MobileStoreTests {
    static func main() async throws {
        let store = MemoryStore()
        let secret = Pairing.newSecret()
        // No test may start a network connection to a real device.
        for address in ["100.64.0.1", "100.127.255.254", "127.0.0.1", "169.254.0.1",
                        "172.32.0.1", "192.0.2.1", "224.0.0.1"] {
            let code = Pairing(address: address, port: 1234, secret: secret)
            store.pairing = code
            let session = MobileSession(credentials: store)
            precondition(!session.paired && !code.onLocalWiFi)
            session.pair(code.code)
            precondition(!session.paired && session.warning != nil && session.attempt == 0)
            precondition(store.pairing?.code == code.code)
        }

        let candidates = ["10.17.31.23", "172.17.31.23", "192.168.167.42"].map {
            Pairing(address: $0, port: 1234, secret: secret)
        }
        for pairing in candidates {
            precondition(pairing.isPrivateLAN)
            let connection = pairing.connect()
            precondition(connection.parameters.requiredInterfaceType == .wifi)
            connection.cancel()
        }
        guard let elsewhere = candidates.first(where: { !$0.onLocalWiFi }) else {
            fatalError("No off-subnet fixture available")
        }
        store.pairing = elsewhere
        let restored = MobileSession(credentials: store)
        precondition(restored.paired)
        restored.reconnect()
        for _ in 0..<100 where restored.retryIn == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(restored.retryIn != nil && restored.attempt == 0 && !restored.connected)
        precondition(restored.unpair() && store.pairing == nil)
        restored.tryDemo()
        precondition(restored.demonstrating && restored.connected && !restored.panes.isEmpty)
        restored.exitDemo()
        precondition(!restored.paired && !restored.connected && restored.panes.isEmpty)
        print("Store variant rejected non-LAN codes, required Wi-Fi and deferred off-subnet reconnect")
    }
}
