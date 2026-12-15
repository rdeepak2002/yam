import CryptoKit
import Foundation
@preconcurrency import Network
import Security

/// The Mac can remember the pairing in its keychain. The QR code is a bearer
/// credential and must never be sent to a logger, a WebView or a URL handler.
struct Pairing: Sendable {
    let address: String
    let port: UInt16
    let secret: Data

    var isVPN: Bool {
        guard let ip = IPv4Address(address)?.rawValue else { return false }
        return ip[0] == 100 && (64...127).contains(ip[1])
    }

    var isPrivateLAN: Bool {
        guard let ip = IPv4Address(address)?.rawValue else { return false }
        return ip[0] == 10 || (ip[0] == 192 && ip[1] == 168)
            || (ip[0] == 172 && (16...31).contains(ip[1]))
    }

    #if YAM_APP_STORE
    // Recheck the directly connected subnet on every reconnect, including
    // saved credentials from development builds. Exclude tunnel interfaces.
    var onLocalWiFi: Bool {
        guard isPrivateLAN, let dest = IPv4Address(address)?.rawValue else { return false }
        let target = dest.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return false }
        defer { freeifaddrs(head) }
        var current = head
        while let interface = current?.pointee {
            current = interface.ifa_next
            guard interface.ifa_flags & UInt32(IFF_UP) != 0,
                  String(cString: interface.ifa_name).hasPrefix("en"),
                  let addr = interface.ifa_addr, addr.pointee.sa_family == AF_INET,
                  let netmask = interface.ifa_netmask else { continue }
            let local = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
            if mask != 0 && local != target && (target & mask) == (local & mask) { return true }
        }
        return false
    }
    #endif

    static func newSecret() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    init(address: String, port: UInt16, secret: Data) {
        self.address = address
        self.port = port
        self.secret = secret
    }

    init?(code: String) {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[0] == "YAM1", IPv4Address(String(parts[1])) != nil,
              let port = UInt16(parts[2]), port != 0, let bytes = Data(base64Encoded: String(parts[3])),
              bytes.count == 32 else { return nil }
        self.init(address: String(parts[1]), port: port, secret: bytes)
    }

    var code: String { "YAM1:\(address):\(port):\(secret.base64EncodedString())" }

    // Network.framework supports this PSK suite through the IANA code point.
    // Explicitly verify the negotiated suite on both ends before processing data.
    private static let suite = tls_ciphersuite_t(rawValue: 0x00A8)!
    static func parameters(secret: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, suite)
        let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let label = Data("yam-mobile-v1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, label as __DispatchData)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 8
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 12
        return NWParameters(tls: tls, tcp: tcp)
    }

    static func authenticated(_ connection: NWConnection) -> Bool {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return false }
        return sec_protocol_metadata_get_negotiated_tls_ciphersuite(tls.securityProtocolMetadata) == suite
    }

    func connect() -> NWConnection {
        let parameters = Self.parameters(secret: secret)
        #if YAM_APP_STORE
        parameters.requiredInterfaceType = .wifi
        #endif
        return NWConnection(host: .init(address), port: .init(rawValue: port)!, using: parameters)
    }
}

enum PanelKind: String, Codable, CaseIterable, Sendable {
    case shell, browser, editor, review, claude, codex, pi
}

enum PanelPlacement: String, Codable, CaseIterable, Sendable {
    case tab, split, down
}

struct MobileFile: Codable, Sendable {
    static let limit = 8 * 1024 * 1024
    static let chunk = 128 * 1024
    let ext: String
    let size: Int
    var bytes: Data?
}

struct SharedPane: Codable, Identifiable, Sendable, Equatable {
    let id, space, name, machine, phase: String
    let agent: String?
    var alert: String?
    let input: Bool
    var spaceID: String?
    var symbol: String?
    enum Content: String, Codable { case preview, editor, review }
    // Absent on older Macs, which only share terminals.
    var content: Content?
    var focusAllowed: Bool?
    var activity: String?
    var extendedKeys: Bool?
    var panelKinds: [PanelKind]?
    var closeAllowed: Bool?
    var filesAllowed: Bool?
    var scrollback: Bool?
    var placeholder: Bool?
    var tabID: String?
    var tabName: String?
    var tabCloseAllowed: Bool?
    // The Mac rebuilds this allowlist from the current share on every open.
    // A saved profile alone never authorizes access from a paired phone.
    func destinations(in panes: [SharedPane], local: [PanelKind]?) -> [String: [PanelKind]] {
        guard panelKinds != nil, let local else { return [:] }
        var choices = ["local": local]
        for pane in panes where pane.machine != "local" {
            if let kinds = pane.panelKinds {
                choices[pane.machine] = kinds.filter { $0 != .browser }
            }
        }
        return choices
    }

    func allows(_ kind: PanelKind, on target: String?, in panes: [SharedPane], local: [PanelKind]?) -> Bool {
        // An older client omits the destination and inherits this panel.
        guard let target else { return panelKinds?.contains(kind) == true }
        return destinations(in: panes, local: local)[target]?.contains(kind) == true
    }

    var sameTabID: String { tabID ?? group }
    var canFocus: Bool { focusAllowed ?? input }
    var group: String { spaceID ?? space }
}

/// Preserve the Mac's order. Different spaces can have the same display name.
struct SharedSpace: Identifiable {
    let id, name: String
    var panes: [SharedPane]

    struct Tab: Identifiable {
        let id: String
        let name: String
        var panes: [SharedPane]
    }
    var tabs: [Tab] {
        var result = [Tab]()
        var indices = [String: Int]()
        for pane in panes {
            if let index = indices[pane.sameTabID] { result[index].panes.append(pane) }
            else {
                indices[pane.sameTabID] = result.count
                result.append(Tab(id: pane.sameTabID, name: pane.tabName ?? "Panels", panes: [pane]))
            }
        }
        return result
    }

    static func sections(_ panes: [SharedPane], matching query: String = "", alertsOnly: Bool = false) -> [Self] {
        var result = [Self]()
        var indices = [String: Int]()
        let terms = query.split(whereSeparator: \.isWhitespace)
        for pane in panes {
            if alertsOnly && pane.alert == nil { continue }
            if !terms.isEmpty {
                let fields = [pane.name, pane.space, pane.tabName ?? "", pane.machine, pane.agent ?? "", pane.alert ?? ""]
                guard terms.allSatisfy({ term in
                    fields.contains { $0.localizedCaseInsensitiveContains(String(term)) }
                }) else { continue }
            }
            if let index = indices[pane.group] {
                result[index].panes.append(pane)
            } else {
                indices[pane.group] = result.count
                result.append(Self(id: pane.group, name: pane.space, panes: [pane]))
            }
        }
        return result
    }
}

/// Only keys handled inside the terminal. Never forward macOS shortcuts.
struct TerminalKey: Codable, Sendable, Equatable {
    enum Key: String, Codable, Sendable, CaseIterable {
        case tab, left, right, up, down, escape, enter, backspace, delete, home, end, pageUp, pageDown, space
        case a, b, c, d, e, f, g, h, i, j, k, l, m, n, o, p, q, r, s, t, u, v, w, x, y, z
    }
    let key: Key
    var control = false
    var alt = false
    var shift = false
}

struct MobileRequest: Codable, Sendable {
    enum Action: String, Codable { case refresh, focus, submit, enter, escape, up, down, key, paste, open, close, attach, closeTab }
    let action: Action
    var pane: String?
    var text: String?
    var key: TerminalKey?
    var renderTerminal: Bool?
    var knownPreview: Data?
    var kind: PanelKind?
    var placement: PanelPlacement?
    var nativeText: Bool?
    var file: MobileFile?
    var tabMembers: [String]?
    var tabID: String?
    var destination: String?
}

struct MobileReply: Codable, Sendable {
    var panes = [SharedPane]()
    var pane: String?
    var output: String?
    var error: String?
    var appearance: MobileAppearance?
    var preview: Data?
    var previewDigest: Data?
    var previewUnchanged: Bool?
    var opened: String?
    // Only a Mac supporting per-panel selection sends this field.
    var localKinds: [PanelKind]?

    // Older clients never send a digest and continue to receive full images.
    // Only reuse pixels for this exact pane and this authenticated refresh.
    mutating func setPreview(_ bytes: Data?, for request: MobileRequest) {
        guard let bytes else { return }
        let digest = Data(SHA256.hash(data: bytes))
        previewDigest = digest
        if request.action == .refresh, request.pane == pane, request.knownPreview == digest {
            previewUnchanged = true
        } else {
            preview = bytes
        }
    }
}

enum LinkError: LocalizedError {
    case disconnected, invalid, authentication, timedOut
    var errorDescription: String? {
        switch self {
        case .disconnected: "The Mac disconnected."
        case .timedOut: "The connection timed out."
        case .invalid: "The other device sent an invalid message."
        case .authentication: "Pairing failed. Scan the current code."
        }
    }
}

/// One request, one reply. Never replay an outstanding command after loss
/// of a reply. Closing the connection unblocks any pending receives.
@MainActor
final class MobileLink {
    let connection: NWConnection
    private let maximum = 256 * 1024

    init(_ connection: NWConnection) { self.connection = connection }

    private var opening: CheckedContinuation<Void, Error>?

    private func finishOpening(_ result: Result<Void, Error>) {
        let waiter = opening
        opening = nil
        waiter?.resume(with: result)
    }

    func start(timeout: Duration = .seconds(6)) async throws {
        // A stalled VPN may never send a TCP or TLS failure. Complete the
        // wait ourselves so Retry doesn't depend on a cancellation callback.
        let watchdog = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.opening != nil else { return }
            self.finishOpening(.failure(LinkError.timedOut))
            self.connection.forceCancel()
        }
        defer { watchdog.cancel() }
        try await withCheckedThrowingContinuation { waiter in
            opening = waiter
            connection.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.opening != nil else { return }
                    switch state {
                    case .ready:
                        self.finishOpening(Pairing.authenticated(self.connection)
                            ? .success(()) : .failure(LinkError.authentication))
                    case .failed(let error), .waiting(let error):
                        self.finishOpening(.failure(error))
                    case .cancelled:
                        self.finishOpening(.failure(LinkError.disconnected))
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
        }
    }

    // Only a negotiated attachment has extra frames. Bound each frame
    // exactly like a regular reply and never accept partial file contents.
    func sendRequest(_ request: MobileRequest) async throws {
        guard let file = request.file else { return try await send(request) }
        guard request.action == .attach, let data = file.bytes, data.count == file.size,
              (1...MobileFile.limit).contains(file.size) else { throw LinkError.invalid }
        var header = request
        header.file?.bytes = nil
        try await send(header)
        for start in stride(from: 0, to: data.count, by: MobileFile.chunk) {
            try await send(data.subdata(in: start..<min(data.count, start + MobileFile.chunk)))
        }
    }

    func receiveRequest() async throws -> MobileRequest {
        var request = try await receive(MobileRequest.self)
        guard let file = request.file else { return request }
        guard request.action == .attach, file.bytes == nil,
              (1...MobileFile.limit).contains(file.size) else { throw LinkError.invalid }
        var data = Data()
        while data.count < file.size {
            let chunk = try await receive(Data.self)
            guard chunk.count == min(MobileFile.chunk, file.size - data.count) else { throw LinkError.invalid }
            data.append(chunk)
        }
        request.file?.bytes = data
        return request
    }

    func send<T: Encodable & Sendable>(_ value: T) async throws {
        // Escaping every slash can double the size of a Base64 preview.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let body = try encoder.encode(value)
        guard body.count <= maximum else { throw LinkError.invalid }
        var count = UInt32(body.count).bigEndian
        var data = withUnsafeBytes(of: &count) { Data($0) }
        data.append(body)
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { waiter.resume(throwing: error) } else { waiter.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { waiter in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let data, data.count == count { waiter.resume(returning: data) }
                else { waiter.resume(throwing: error ?? LinkError.disconnected) }
            }
        }
    }

    func receive<T: Decodable & Sendable>(_ type: T.Type) async throws -> T {
        let length = try await read(4).reduce(0) { ($0 << 8) + Int($1) }
        guard (1...maximum).contains(length) else { throw LinkError.invalid }
        let body = try await read(length)
        return try JSONDecoder().decode(T.self, from: body)
    }

    func deadline() -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.close()
        }
    }

    func close() {
        finishOpening(.failure(LinkError.disconnected))
        connection.cancel()
    }
}
