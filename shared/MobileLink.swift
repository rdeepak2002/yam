import CryptoKit
import Foundation
@preconcurrency import Network
import Security

/// A session belongs to the running desktop. The QR code is a bearer
/// credential and must never be sent to a logger, a WebView or a URL handler.
struct Pairing: Sendable {
    let address: String
    let port: UInt16
    let secret: Data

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
        NWConnection(host: .init(address), port: .init(rawValue: port)!, using: Self.parameters(secret: secret))
    }
}

struct SharedPane: Codable, Identifiable, Sendable, Equatable {
    let id, space, name, machine, phase: String
    let agent, alert: String?
    let input: Bool
    var spaceID: String?
    var symbol: String?
    enum Content: String, Codable { case preview, editor, review }
    // Absent on older Macs, which only share terminals.
    var content: Content?
    var focusAllowed: Bool?
    var activity: String?
    var extendedKeys: Bool?
    var canFocus: Bool { focusAllowed ?? input }
    var group: String { spaceID ?? space }
}

/// Preserve the Mac's order. Different spaces can have the same display name.
struct SharedSpace: Identifiable {
    let id, name: String
    var panes: [SharedPane]

    static func sections(_ panes: [SharedPane], matching query: String = "", alertsOnly: Bool = false) -> [Self] {
        var result = [Self]()
        var indices = [String: Int]()
        let terms = query.split(whereSeparator: \.isWhitespace)
        for pane in panes {
            if alertsOnly && pane.alert == nil { continue }
            if !terms.isEmpty {
                let fields = [pane.name, pane.space, pane.machine, pane.agent ?? "", pane.alert ?? ""]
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
    enum Action: String, Codable { case refresh, focus, submit, enter, escape, up, down, key, paste }
    let action: Action
    var pane: String?
    var text: String?
    var key: TerminalKey?
    var renderTerminal: Bool?
    var knownPreview: Data?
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
    case disconnected, invalid, authentication
    var errorDescription: String? {
        switch self {
        case .disconnected: "The Mac disconnected."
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

    private var opening = false

    func start() async throws {
        opening = true
        let watchdog = deadline()
        defer { watchdog.cancel() }
        try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.opening else { return }
                    switch state {
                    case .ready:
                        self.opening = false
                        if Pairing.authenticated(self.connection) { waiter.resume() }
                        else { waiter.resume(throwing: LinkError.authentication) }
                    case .failed(let error), .waiting(let error):
                        self.opening = false
                        waiter.resume(throwing: error)
                    case .cancelled:
                        self.opening = false
                        waiter.resume(throwing: LinkError.disconnected)
                    default: break
                    }
                }
            }
            connection.start(queue: .main)
        }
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

    func close() { connection.cancel() }
}
