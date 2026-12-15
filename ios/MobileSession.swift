import Foundation
import Observation
import Network
import Security

// Give changing app previews more turns without polling terminal history
// at video rates. Keep only the current pair and one request in flight.
struct PreviewCadence {
    private var moving = [String: ContinuousClock.Instant]()
    private var lastPoll = [String: ContinuousClock.Instant]()

    mutating func received(_ id: String, changed: Bool, now: ContinuousClock.Instant) {
        lastPoll[id] = now
        if changed { moving[id] = now }
    }

    mutating func next(_ primary: String?, _ secondary: String?, now: ContinuousClock.Instant,
                       lowPower: Bool) -> (id: String?, delay: Duration) {
        let visible = [primary, secondary].compactMap { $0 }
        lastPoll = lastPoll.filter { visible.contains($0.key) }
        moving = moving.filter { visible.contains($0.key) && now - $0.value < .milliseconds(600) }
        guard let primary else { return (nil, .milliseconds(1600)) }
        if let missing = visible.first(where: { lastPoll[$0] == nil }) {
            return (missing, .zero)
        }
        // Limit total capture bandwidth even when both panes are animated.
        let frame: Duration = lowPower ? .milliseconds(200) : .milliseconds(75)
        func deadline(_ id: String) -> ContinuousClock.Instant {
            let period: Duration = moving[id] == nil ? .milliseconds(500) : frame
            return (lastPoll[id] ?? now) + period
        }
        let first = visible.min { deadline($0) < deadline($1) } ?? primary
        return (first, max(moving.isEmpty ? .milliseconds(40) : frame, deadline(first) - now))
    }
}

// Read state is local to this device. Never focus a Mac panel or grant
// input access just to clear a badge on a view-only phone.
struct CompletionInbox {
    private var read = [String: String]()

    mutating func markRead(_ id: String, _ message: String) { read[id] = message }

    mutating func update(_ incoming: [SharedPane], viewing: String?) -> [SharedPane] {
        var result = incoming
        var next = [String: String]()
        for i in result.indices {
            let pane = incoming[i]
            guard let alert = pane.alert,
                  pane.activity == "Done" || alert.hasSuffix("finished its turn"),
                  pane.id == viewing || read[pane.id] == alert else { continue }
            next[pane.id] = alert
            result[i].alert = nil
        }
        read = next
        return result
    }
}

extension SharedPane {
    var isClaude: Bool { content == nil && agent == "Claude Code" }

    // An OSC title can reach the Mac before the agent is detected. iOS
    // renders the spinner in that initial title as a green emoji.
    var panelName: String {
        guard isClaude, let first = name.unicodeScalars.first,
              "✳✻✽✶✢✱".unicodeScalars.contains(first),
              let space = name.firstIndex(where: \.isWhitespace), space == name.index(after: name.startIndex)
        else { return name }
        let caption = name[space...].drop(while: \.isWhitespace)
        return caption.isEmpty ? "Claude Code" : String(caption)
    }
}

/// Resolve the selection once, even when the last panel in a large space is active.
struct PanelSelection {
    let active: SharedPane?
    let siblings: [SharedPane]

    init(_ panes: [SharedPane], selected: String?) {
        let match = selected.flatMap { id in panes.first { $0.id == id } }
        active = match
        siblings = match.map { pane in panes.filter { $0.group == pane.group && $0.sameTabID == pane.sameTabID } } ?? []
    }

    func visible(paired: Bool, companion: String?) -> [SharedPane] {
        guard let active else { return [] }
        guard paired else { return [active] }
        let other = siblings.first { $0.id == companion && $0.id != active.id }
            ?? siblings.first { $0.id != active.id }
        return siblings.filter { $0.id == active.id || $0.id == other?.id }
    }
}

enum PanelArrangement: String, CaseIterable {
    case automatic = "Automatic"
    case columns = "Side by side"
    case rows = "Stacked"

    // Compare the visible image area in each layout. Allow for the
    // additional title bar in a stack and prefer columns for close calls.
    func stack(width: CGFloat, height: CGFloat, ratios: [CGFloat]) -> Bool {
        guard height >= 270 else { return false }
        guard self == .automatic else { return self == .rows }
        guard ratios.count == 2, ratios.allSatisfy({ $0.isFinite && $0 > 0 }) else { return false }
        func area(_ w: CGFloat, _ h: CGFloat) -> CGFloat {
            ratios.reduce(0) { sum, ratio in
                let fitted = min(w, h * ratio)
                return sum + fitted * fitted / ratio
            }
        }
        return area(width, height / 2 - 40) > 1.1 * area(width / 2, height - 44)
    }
}

@MainActor protocol PairingStore {
    func load() -> Pairing?
    func save(_ pairing: Pairing) -> Bool
    func clear() -> Bool
}

struct KeychainPairing: PairingStore {
    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.yam.mobile",
         kSecAttrAccount as String: "desktop"]
    }

    func load() -> Pairing? {
        var fields = query
        fields[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return Pairing(code: String(decoding: data, as: UTF8.self))
    }

    func save(_ pairing: Pairing) -> Bool {
        let change: [String: Any] = [
            kSecValueData as String: Data(pairing.code.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let result = SecItemUpdate(query as CFDictionary, change as CFDictionary)
        if result != errSecItemNotFound { return result == errSecSuccess }
        return SecItemAdd(query.merging(change) { _, new in new } as CFDictionary, nil) == errSecSuccess
    }

    func clear() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

@MainActor @Observable
final class MobileSession {
    private let credentials: any PairingStore
    private var pairing: Pairing?
    var usesVPN: Bool { pairing?.isVPN == true }
    var destination: String {
        guard let pairing else { return "" }
        let route = pairing.isVPN ? "Tailscale / VPN" : pairing.address == "127.0.0.1" ? "Simulator" : "Local network"
        return "\(route) · \(pairing.address):\(pairing.port)"
    }
    private(set) var retryIn: Int?
    private(set) var connectionHint = ""
    private(set) var attempt = 0
    private(set) var pairingRevision = 0
    private var link: MobileLink?
    private var worker: Task<Void, Never>?
    private var pending: MobileRequest?
    @ObservationIgnored private var accepted: (@MainActor () -> Void)?
    @ObservationIgnored private var refreshDelay: Task<Void, Never>?
    private(set) var appearance = MobileAppearance.initial
    private var inbox = CompletionInbox()
    private(set) var panes = [SharedPane]() {
        didSet { if panes.isEmpty { localKinds = nil } }
    }
    private(set) var localKinds: [PanelKind]?
    private(set) var connected = false
    private(set) var sending = false
    private(set) var status = "Connecting…"
    private(set) var selected: String?
    private(set) var companion: String?
    private var output = [String: String]()
    var renderTerminal = false {
        didSet { if renderTerminal != oldValue { refreshDelay?.cancel() } }
    }
    private(set) var previews = [String: Data]()
    private var digests = [String: Data]()

    func text(for id: String) -> String { demo?.output(for: id) ?? output[id] ?? "" }

    // Keep only the two visible buffers. The input destination is always selected.
    func watch(_ id: String?) {
        let next = id == selected ? nil : id
        guard companion != next else { return }
        companion = next
        trimBuffers()
        refreshDelay?.cancel()
    }

    private func trimBuffers() {
        digests = digests.filter { $0.key == selected || $0.key == companion }
        previews = previews.filter { $0.key == selected || $0.key == companion }
        output = output.filter { $0.key == selected || $0.key == companion }
    }
    var warning: String?
    private var demo: DemoWorkspace?
    var demonstrating: Bool { demo != nil }
    var paired: Bool { pairing != nil || demonstrating }

    func tryDemo() {
        guard pairing == nil else { return }
        let examples = DemoWorkspace()
        demo = examples
        panes = examples.panes
        selected = DemoWorkspace.review
        connected = true
        status = "Offline demo"
    }

    func exitDemo() {
        guard demonstrating else { return }
        demo = nil
        selected = nil
        companion = nil
        output.removeAll()
        previews.removeAll()
        digests.removeAll()
        panes = []
        connected = false
    }

    init(credentials: any PairingStore = KeychainPairing()) {
        self.credentials = credentials
        pairing = credentials.load()
        #if YAM_APP_STORE
        if pairing?.isPrivateLAN == false { pairing = nil }
        #endif
        #if DEBUG && targetEnvironment(simulator)
        // A simulator has no camera. Tests can supply a loopback-only QR payload
        // inside the app's private temporary directory instead of using a clipboard.
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("test-pairing")
        guard let code = try? String(contentsOf: path, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: path)
        if let local = Pairing(code: code), local.address == "127.0.0.1" { pairing = local }
        #endif
    }

    func pair(_ code: String) {
        guard !demonstrating else { return }
        guard let value = Pairing(code: code) else {
            warning = "Scan a YAM code from Settings → Mobile or paste the full code."
            return
        }
        #if YAM_APP_STORE
        guard value.isPrivateLAN else {
            warning = "Choose Local network on your own Mac, then scan its code on the same Wi-Fi."
            return
        }
        #elseif os(iOS) && !targetEnvironment(simulator)
        guard value.isPrivateLAN || value.isVPN else {
            warning = "Choose Local network or Tailscale on the Mac and scan a new code."
            return
        }
        #endif
        warning = nil
        if value.code != pairing?.code {
            inbox = CompletionInbox()
            selected = nil
            companion = nil
            pairingRevision += 1
            attempt = 0
        }
        pairing = value
        reconnect()
    }

    func suspend() {
        guard !demonstrating else { return }
        panes = []
        output.removeAll()
        previews.removeAll()
        digests.removeAll()
        retryIn = nil
        worker?.cancel()
        worker = nil
        refreshDelay?.cancel()
        refreshDelay = nil
        link?.close()
        link = nil
        connected = false
        if sending { warning = "Delivery is uncertain. Check the terminal before sending again." }
        sending = false
        pending = nil
        accepted = nil
    }

    func unpair() -> Bool {
        guard !demonstrating else { return false }
        guard credentials.clear() else {
            warning = "Can’t remove the saved pairing. Unlock your device and try again."
            return false
        }
        suspend()
        pairing = nil
        inbox = CompletionInbox()
        attempt = 0
        connectionHint = ""
        appearance = .initial
        selected = nil
        companion = nil
        output.removeAll()
        previews.removeAll()
        digests.removeAll()
        panes = []
        warning = nil
        status = "Not paired"
        return true
    }

    func select(_ id: String) {
        guard selected != id, panes.contains(where: { $0.id == id }) else { return }
        if let index = panes.firstIndex(where: { $0.id == id }),
           let message = panes[index].alert,
           panes[index].activity == "Done" || message.hasSuffix("finished its turn") {
            var viewed = panes[index]
            inbox.markRead(id, message)
            viewed.alert = nil
            panes[index] = viewed
        }
        if id == companion { companion = selected }
        selected = id
        trimBuffers()
        refreshDelay?.cancel()
    }

    @discardableResult
    func send(_ action: MobileRequest.Action, to id: String, text: String? = nil, key: TerminalKey? = nil,
              kind: PanelKind? = nil, placement: PanelPlacement? = nil, file: MobileFile? = nil,
              tabMembers: [String]? = nil, destination: String? = nil, onAccepted: (@MainActor () -> Void)? = nil) -> Bool {
        guard connected, !sending, selected == id, let pane = panes.first(where: { $0.id == id }) else { return false }
        switch action {
        case .open:
            guard let kind, pane.allows(kind, on: destination, in: panes, local: localKinds) else {
                warning = "That panel or machine is no longer available."
                return false
            }
        case .close: guard pane.closeAllowed == true else { return false }
        case .closeTab:
            guard pane.tabCloseAllowed == true, let tabMembers,
                  panes.filter({ $0.tabID == pane.tabID }).map(\.id) == tabMembers else {
                warning = "The tab changed. Review its panels and try again."
                return false
            }
        case .attach: guard pane.filesAllowed == true, pane.input, file != nil else { return false }
        case .focus: guard pane.canFocus else { return false }
        default: guard pane.input else { return false }
        }
        if demonstrating {
            demo?.apply(action, to: id, text: text)
            panes = demo?.panes ?? []
            onAccepted?()
            return true
        }
        pending = MobileRequest(action: action, pane: id, text: text, key: key, kind: kind, placement: placement, nativeText: true, file: file, tabMembers: tabMembers, tabID: pane.tabID, destination: destination)
        accepted = onAccepted
        sending = true
        refreshDelay?.cancel()
        return true
    }

    func reconnect() {
        suspend()
        guard let pairing else { return }
        status = "Connecting to Mac…"
        connectionHint = ""
        worker = Task {
            var delay = 2
            while !Task.isCancelled {
                #if YAM_APP_STORE
                guard pairing.onLocalWiFi else {
                    status = "Join your Mac’s Wi-Fi"
                    connectionHint = "Use the Local network code from your own Mac on the same Wi-Fi network."
                    retryIn = 3
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                    continue
                }
                #endif
                let current = MobileLink(pairing.connect())
                attempt += 1
                retryIn = nil
                link = current
                if connectionHint.isEmpty { status = usesVPN ? "Connecting over VPN…" : "Connecting to Mac…" }
                do {
                    try await current.start()
                    try Task.checkCancellation()
                    if credentials.load()?.code != pairing.code && !credentials.save(pairing) {
                        warning = "Your phone couldn’t save this pairing. Scan again after relaunch."
                    }
                    try await listen(current)
                } catch {
                    current.close()
                    guard !Task.isCancelled else { return }
                    if connected { delay = 2 }
                    connected = false
                    link = nil
                    output.removeAll()
                    previews.removeAll()
                    digests.removeAll()
                    panes = []
                    if sending { warning = "Delivery is uncertain. Check the terminal before sending again." }
                    sending = false
                    pending = nil
                    accepted = nil
                    switch error {
                    case NWError.tls, LinkError.authentication: status = "Scan a new pairing code"
                    case NWError.posix(.ECONNREFUSED): status = "Check Mac sharing"
                    default: status = usesVPN ? "Check your VPN connection" : "Mac unavailable"
                    }
                    connectionHint = Self.hint(for: error, vpn: pairing.isVPN)
                    for remaining in (1...delay).reversed() {
                        retryIn = remaining
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    }
                    delay = min(delay * 2, 15)
                }
            }
        }
    }

    static func hint(for error: Error, vpn: Bool) -> String {
        switch error {
        case NWError.posix(.ECONNREFUSED):
            "This port refused the connection. Check the address and port in YAM → Settings → Mobile. If sharing restarted, scan the new code."
        case NWError.tls, LinkError.authentication:
            "The pairing code was rejected. Scan the current code from YAM → Settings → Mobile."
        default:
            vpn ? "No reply over the VPN. Check that this device and your Mac appear online in Tailscale."
                : "Connect both devices to the same Wi-Fi. Allow Local Network access for YAM Mobile in Settings."
        }
    }

    private func listen(_ current: MobileLink) async throws {
        var cadence = PreviewCadence()
        var opened: String?
        func nextPoll() -> (id: String?, delay: Duration) {
            cadence.next(selected, companion, now: .now, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        }
        while !Task.isCancelled {
            let focus = selected
            let second = companion
            let refresh = nextPoll().id
            let oldMac = panes.first(where: { $0.id == refresh })?.scrollback != true
            let request = pending ?? MobileRequest(action: .refresh, pane: refresh,
                                                   renderTerminal: renderTerminal || oldMac,
                                                   knownPreview: refresh.flatMap { digests[$0] }, nativeText: true)
            pending = nil
            let timeout = current.deadline()
            defer { timeout.cancel() }
            try await current.sendRequest(request)
            let answer = try await current.receive(MobileReply.self)
            try Task.checkCancellation()
            if !connected {
                connected = true
                attempt = 0
                connectionHint = ""
                status = "Connected"
            }
            let next = answer.appearance ?? .initial
            if appearance != next { appearance = next }
            let visible = selected ?? answer.panes.first(where: { $0.alert != nil })?.id
            let updated = inbox.update(answer.panes, viewing: visible)
            if panes != updated { panes = updated }
            if localKinds != answer.localKinds { localKinds = answer.localKinds }
            if let id = answer.opened { opened = id }
            if let id = opened, panes.contains(where: { $0.id == id }) {
                select(id)
                opened = nil
            }
            if let selected, !panes.contains(where: { $0.id == selected }) {
                self.selected = nil
                output.removeAll()
                previews.removeAll()
                digests.removeAll()
            }
            if selected == nil {
                selected = (panes.first { $0.alert != nil } ?? panes.first)?.id
            }
            if let companion, companion == selected || !panes.contains(where: { $0.id == companion }) {
                watch(nil)
            }
            if request.action == .refresh, let id = answer.pane, id == selected || id == companion, panes.contains(where: { $0.id == id }) {
                if output[id] != answer.output { output[id] = answer.output }
                // A panel can leave the visible pair and return mid-request.
                // If its pixels were evicted, the next poll asks for a full frame.
                if answer.previewUnchanged != true {
                    if previews[id] != answer.preview { previews[id] = answer.preview }
                    digests[id] = answer.preview == nil ? nil : answer.previewDigest
                }
            }
            if let error = answer.error { warning = error }
            if request.action != .refresh {
                if answer.error == nil { accepted?() }
                accepted = nil
                sending = false
                cadence = PreviewCadence()
                try await Task.sleep(for: .milliseconds(65))
                continue
            }
            // Sleep once between frames. Input and view changes interrupt
            // this delay, even when the Mac has no panels open.
            guard pending == nil, focus == selected, second == companion,
                  (renderTerminal || oldMac) == request.renderTerminal else { continue }
            if let refresh {
                let changed = answer.pane == refresh && answer.preview != nil &&
                    answer.previewDigest != nil && answer.previewDigest != request.knownPreview &&
                    panes.first(where: { $0.id == refresh })?.content == .preview
                cadence.received(refresh, changed: changed, now: .now)
            }
            let interval = nextPoll().delay
            let delay = Task<Void, Never> { try? await Task.sleep(for: interval) }
            refreshDelay = delay
            await delay.value
            try Task.checkCancellation()
            refreshDelay = nil
        }
    }
}
