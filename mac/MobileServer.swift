import Foundation
@preconcurrency import Network
import Observation

/// A Mac can have several VPNs. Match the interface and address range, and
/// show the address for comparison with Tailscale before the user opts in.
struct SharingNetwork: Hashable {
    enum Kind { case lan, tailnet, simulator }

    let address: String
    let kind: Kind

    var label: String {
        switch kind {
        case .lan: "Local network · \(address)"
        case .tailnet: "Tailscale / VPN · \(address)"
        case .simulator: "This Mac · iOS Simulator"
        }
    }

    static func kind(interface: String, ip: String) -> Kind? {
        guard let ipv4 = IPv4Address(ip) else { return nil }
        let bytes = ipv4.rawValue
        if interface.hasPrefix("utun"), bytes[0] == 100, (64...127).contains(bytes[1]) {
            return .tailnet
        }
        guard interface.hasPrefix("en") else { return nil }
        if bytes[0] == 10 || bytes.starts(with: [192, 168])
            || (bytes[0] == 172 && (16...31).contains(bytes[1])) { return .lan }
        return nil
    }

    static let simulator = SharingNetwork(address: "127.0.0.1", kind: .simulator)

    func refreshed(in available: [Self]) -> Self {
        // Multiple VPNs can share the same address range. Keep only the
        // exact choice across Stop/Start and fall back to this Mac alone.
        available.contains(self) ? self : .simulator
    }

    // Loopback remains available to the automated host and protocol tests.
    // A real phone cannot use a code addressed to this Mac’s simulator.
    static func choices(from networks: [Self] = available(),
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> [Self] {
        networks.filter { $0.kind != .simulator || environment["YAM_SHOW_IOS_SIMULATOR"] == "1" }
    }

    static func available() -> [SharingNetwork] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0 else { return [.simulator] }
        defer { freeifaddrs(head) }
        var local = [SharingNetwork]()
        var vpn = [SharingNetwork]()
        var current = head
        while let item = current?.pointee {
            current = item.ifa_next
            guard item.ifa_flags & UInt32(IFF_UP) != 0,
                  let socket = item.ifa_addr, socket.pointee.sa_family == AF_INET else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(socket, socklen_t(socket.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard let kind = kind(interface: String(cString: item.ifa_name), ip: ip) else { continue }
            let item = SharingNetwork(address: ip, kind: kind)
            if kind == .tailnet { vpn.append(item) } else { local.append(item) }
        }
        return local + [.simulator] + vpn
    }
}

/// All follows new panels. Switching to a subset freezes membership so a
/// later split can't unexpectedly become visible to an existing pairing.
struct MobileAccess: Codable, Equatable {
    private(set) var subset: Set<String>?
    var allowInput = true
    var all: Bool { subset == nil }

    func contains(_ id: String) -> Bool { subset?.contains(id) ?? true }

    mutating func shareAll(_ enabled: Bool, current: Set<String>) {
        subset = enabled ? nil : current
    }

    mutating func select(_ id: String, enabled: Bool, current: Set<String>) {
        if subset == nil { subset = current }
        if enabled { subset?.insert(id) } else { subset?.remove(id) }
    }

    mutating func retain(_ ids: Set<String>) {
        if let subset, !subset.isSubset(of: ids) { self.subset = subset.intersection(ids) }
    }
}

private extension SharedPane {
    static let sidebarBytes = 160

    // Leave identity, order and permissions intact. Agent alerts and OSC
    // titles can be much longer than the two lines shown on the phone.
    func compactLabel(alertLimit: Int) -> Self {
        func clip(_ text: String, limit: Int = Self.sidebarBytes) -> String {
            let bytes = text.utf8.prefix(limit)
            guard bytes.endIndex != text.endIndex else { return text }
            var end = bytes.endIndex
            while end.samePosition(in: text.unicodeScalars) == nil {
                end = text.utf8.index(before: end)
            }
            return String(text.unicodeScalars[..<end]) + "…"
        }
        return Self(id: id, space: clip(space), name: clip(name), machine: clip(machine), phase: phase,
                    agent: agent, alert: alert.map { clip($0, limit: alertLimit) }, input: input, spaceID: spaceID,
                    symbol: symbol, content: content, focusAllowed: focusAllowed,
                    activity: activity, extendedKeys: extendedKeys, panelKinds: panelKinds,
                    closeAllowed: closeAllowed, filesAllowed: filesAllowed, scrollback: scrollback, placeholder: placeholder,
                    tabID: tabID, tabName: tabName.map { clip($0) }, tabCloseAllowed: tabCloseAllowed)
    }
}

// Size rejection happens before the link writes any bytes. Retry only
// encoding the reply, never the input that produced it. Keep labels stable
// when a digest-only refresh follows a full preview on this connection.
@MainActor
private struct ReplyBudget {
    private static let messageBytes = 32 * 1024
    private var compact = false
    private var rowLimit: Int?
    private var recent = [String]()
    private var alertLimit = Self.messageBytes

    // A wide device requests its two visible panels in alternation.
    // Remember IDs only. Permissions and text always come from this reply.
    private func rows(_ panes: [SharedPane], limit: Int) -> [SharedPane] {
        guard panes.count > limit else { return panes }
        let keep = recent.suffix(limit)
        var remaining = limit - panes.filter { keep.contains($0.id) }.count
        var rows = [SharedPane]()
        for pane in panes {
            if !keep.contains(pane.id) {
                guard remaining > 0 else { continue }
                remaining -= 1
            }
            rows.append(pane)
            if rows.count == limit { break }
        }
        return rows
    }

    mutating func send(_ reply: MobileReply, over link: MobileLink) async throws {
        if let id = reply.pane, recent.last != id {
            if !recent.contains(id) { alertLimit = Self.messageBytes }
            if recent.count == 2 { recent.removeFirst() }
            recent.append(id)
        }
        if !compact {
            do { return try await link.send(reply) }
            catch LinkError.invalid { compact = true }
        }
        var response = reply
        if let rowLimit, reply.panes.count <= rowLimit { self.rowLimit = nil }
        // Keep both open messages readable. Reduce their allowance before
        // dropping any rows, even when escaping text expands the encoded size.
        while true {
            let count = rowLimit ?? reply.panes.count
            response.panes = rows(reply.panes, limit: count).map { pane in
                pane.compactLabel(alertLimit: recent.contains(pane.id) ? alertLimit : SharedPane.sidebarBytes)
            }
            do { return try await link.send(response) }
            catch LinkError.invalid {
                let longest = response.panes.filter { recent.contains($0.id) }
                    .compactMap { $0.alert?.utf8.count }.max() ?? 0
                if alertLimit > SharedPane.sidebarBytes && longest > SharedPane.sidebarBytes {
                    alertLimit = max(SharedPane.sidebarBytes, min(alertLimit, longest) / 4)
                    continue
                }
                guard count > 1 else { throw LinkError.invalid }
                if rowLimit == nil, response.error == nil {
                    response.error = "Only part of this large workspace fits. Share fewer panels in YAM → Settings → Mobile."
                }
                rowLimit = count / 2
                alertLimit = Self.messageBytes
            }
        }
    }
}

@MainActor @Observable
final class MobileServer {
    private var listener: NWListener?
    private var rebind: Task<Void, Never>?
    private var clients = [UUID: MobileLink]()
    private var handshakes = [MobileLink]()
    var paired: Int { clients.count }
    private(set) var invitation: Pairing?
    private(set) var error: String?
    var running: Bool { listener != nil || rebind != nil }

    func start(address: String, resume: Pairing? = nil, retries: Int = 3, ready: (@MainActor (Pairing) -> Void)? = nil,
               reply: @escaping @MainActor (MobileRequest) async -> MobileReply) {
        stop()
        guard SharingNetwork.available().contains(where: { $0.address == address }) else {
            error = "This network is no longer available. Refresh the list and choose a network."
            return
        }
        error = nil
        guard resume == nil || (resume?.address == address && resume?.port != 0 && resume?.secret.count == 32) else {
            error = "The saved network does not match. Stop sharing and pair again."
            return
        }
        let secret = resume?.secret ?? Pairing.newSecret()
        let parameters = Pairing.parameters(secret: secret)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: .init(address),
            port: resume.flatMap { NWEndpoint.Port(rawValue: $0.port) } ?? .any)
        do {
            let server = try NWListener(using: parameters)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                Task { @MainActor in
                    guard let self, let server, self.listener === server else { return }
                    switch state {
                    case .ready:
                        guard let port = server.port else { self.stop(); return }
                        guard resume == nil || port.rawValue == resume?.port else {
                            self.stop()
                            self.error = "The saved port is unavailable. Stop sharing and pair again."
                            return
                        }
                        self.error = nil
                        let invite = Pairing(address: address, port: port.rawValue, secret: secret)
                        self.invitation = invite
                        ready?(invite)
                    case .waiting:
                        self.error = "Waiting for the selected network. Check Wi-Fi or connect Tailscale."
                    case .failed(.posix(.EADDRINUSE)) where resume != nil && retries > 0:
                        // A rapid restart can race the previous listener's asynchronous cancellation.
                        // Never choose another port or rotate the key behind a paired phone's back.
                        self.stop()
                        self.rebind = Task { [weak self] in
                            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                            self?.start(address: address, resume: resume, retries: retries - 1,
                                        ready: ready, reply: reply)
                        }
                    case .failed(let reason):
                        self.stop()
                        self.error = "Sharing couldn’t start on the selected network. \(reason.localizedDescription)"
                    default: break
                    }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                Task { @MainActor in
                    guard let self, let server, self.listener === server, self.paired < 4
                    else { connection.cancel(); return }
                    await self.serve(MobileLink(connection), reply: reply)
                }
            }
            server.start(queue: .main)
        } catch { self.error = error.localizedDescription }
    }

    private func serve(_ link: MobileLink, reply: @MainActor (MobileRequest) async -> MobileReply) async {
        let id = UUID()
        // Incomplete handshakes must not occupy a paired device's slot.
        // Bound pending work separately, dropping the oldest idle attempt.
        if handshakes.count >= 8 { handshakes.removeFirst().close() }
        handshakes.append(link)
        defer {
            handshakes.removeAll { $0 === link }
            clients[id] = nil
            link.close()
        }
        do {
            try await link.start()
            guard let index = handshakes.firstIndex(where: { $0 === link }), paired < 4 else { return }
            handshakes.remove(at: index)
            clients[id] = link
            var budget = ReplyBudget()
            while clients[id] != nil {
                let timeout = link.deadline()
                defer { timeout.cancel() }
                let request = try await link.receiveRequest()
                guard clients[id] != nil else { return }
                let response = await reply(request)
                guard clients[id] != nil else { return }
                try await budget.send(response, over: link)
            }
        } catch { /* A sleeping phone reconnects when it becomes active. */ }
    }

    func stop() {
        rebind?.cancel()
        rebind = nil
        listener?.cancel()
        listener = nil
        invitation = nil
        handshakes.forEach { $0.close() }
        handshakes.removeAll()
        clients.values.forEach { $0.close() }
        clients.removeAll()
    }
}
