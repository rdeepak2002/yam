import Foundation
import Observation
import Security

private enum Credential {
    static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "dev.yam.mobile",
         kSecAttrAccount as String: "desktop"]
    }

    static func load() -> Pairing? {
        var fields = query
        fields[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(fields as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return Pairing(code: String(decoding: data, as: UTF8.self))
    }

    static func save(_ pairing: Pairing) -> Bool {
        guard clear() else { return false }
        var fields = query
        fields[kSecValueData as String] = Data(pairing.code.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(fields as CFDictionary, nil) == errSecSuccess
    }

    static func clear() -> Bool {
        let result = SecItemDelete(query as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}

@MainActor @Observable
final class MobileSession {
    private var pairing = Credential.load()
    private var link: MobileLink?
    private var worker: Task<Void, Never>?
    private var pending: MobileRequest?
    private(set) var appearance = MobileAppearance.initial
    private(set) var panes = [SharedPane]()
    private(set) var connected = false
    private(set) var sending = false
    private(set) var status = "Connecting…"
    private(set) var selected: String?
    private(set) var companion: String?
    private var output = [String: String]()
    var renderTerminal = true
    private(set) var previews = [String: Data]()

    func text(for id: String) -> String { demo?.output(for: id) ?? output[id] ?? "" }

    // Keep only the two visible buffers. The input destination is always selected.
    func watch(_ id: String?) {
        let next = id == selected ? nil : id
        guard companion != next else { return }
        companion = next
        trimBuffers()
    }

    private func trimBuffers() {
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
        panes = []
        connected = false
    }

    #if DEBUG && targetEnvironment(simulator)
    // A simulator has no camera. Tests can supply a loopback-only QR payload
    // inside the app's private temporary directory instead of using a clipboard.
    init() {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("test-pairing")
        guard let code = try? String(contentsOf: path, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: path)
        if let local = Pairing(code: code), local.address == "127.0.0.1" { pairing = local }
    }
    #endif

    func pair(_ code: String) {
        guard !demonstrating else { return }
        guard let value = Pairing(code: code) else {
            warning = "Scan a YAM code from Settings → Mobile or paste the full code."
            return
        }
        pairing = value
        reconnect()
    }

    func suspend() {
        guard !demonstrating else { return }
        panes = []
        output.removeAll()
        previews.removeAll()
        worker?.cancel()
        worker = nil
        link?.close()
        link = nil
        connected = false
        if sending { warning = "Delivery is uncertain. Check the terminal before sending again." }
        sending = false
        pending = nil
    }

    func unpair() -> Bool {
        guard !demonstrating else { return false }
        guard Credential.clear() else {
            warning = "Can’t remove the saved pairing. Unlock your device and try again."
            return false
        }
        suspend()
        pairing = nil
        appearance = .initial
        selected = nil
        companion = nil
        output.removeAll()
        previews.removeAll()
        panes = []
        warning = nil
        status = "Not paired"
        return true
    }

    func select(_ id: String) {
        guard selected != id, panes.contains(where: { $0.id == id }) else { return }
        if id == companion { companion = selected }
        selected = id
        trimBuffers()
    }

    @discardableResult
    func send(_ action: MobileRequest.Action, to id: String, text: String? = nil, key: TerminalKey? = nil) -> Bool {
        guard connected, !sending, selected == id, panes.contains(where: { $0.id == id && (action == .focus ? $0.canFocus : $0.input) }) else { return false }
        if demonstrating {
            demo?.apply(action, to: id, text: text)
            panes = demo?.panes ?? []
            return true
        }
        pending = MobileRequest(action: action, pane: id, text: text, key: key)
        sending = true
        return true
    }

    func reconnect() {
        suspend()
        guard let pairing else { return }
        worker = Task {
            var delay = 1
            while !Task.isCancelled {
                let current = MobileLink(pairing.connect())
                link = current
                status = "Connecting to Mac…"
                do {
                    try await current.start()
                    try Task.checkCancellation()
                    if Credential.load()?.secret != pairing.secret && !Credential.save(pairing) {
                        warning = "Your phone couldn’t save this pairing. Scan again after relaunch."
                    }
                    delay = 1
                    try await listen(current)
                } catch {
                    current.close()
                    guard !Task.isCancelled else { return }
                    connected = false
                    link = nil
                    output.removeAll()
                    previews.removeAll()
                    panes = []
                    if sending { warning = "Delivery is uncertain. Check the terminal before sending again." }
                    sending = false
                    pending = nil
                    status = "Mac unavailable · Retrying in \(delay)s"
                    try? await Task.sleep(for: .seconds(delay))
                    delay = min(delay * 2, 15)
                }
            }
        }
    }

    private func listen(_ current: MobileLink) async throws {
        var last: String?
        while !Task.isCancelled {
            let focus = selected
            let second = companion
            let refresh = (last == focus ? second : nil) ?? focus
            let request = pending ?? MobileRequest(action: .refresh, pane: refresh, renderTerminal: renderTerminal)
            last = request.pane
            pending = nil
            let timeout = current.deadline()
            defer { timeout.cancel() }
            try await current.send(request)
            let answer = try await current.receive(MobileReply.self)
            try Task.checkCancellation()
            connected = true
            status = "Connected"
            let next = answer.appearance ?? .initial
            if appearance != next { appearance = next }
            if panes != answer.panes { panes = answer.panes }
            if let selected, !panes.contains(where: { $0.id == selected }) {
                self.selected = nil
                output.removeAll()
                previews.removeAll()
            }
            if selected == nil {
                selected = (panes.first { $0.alert != nil } ?? panes.first)?.id
            }
            if let companion, companion == selected || !panes.contains(where: { $0.id == companion }) {
                watch(nil)
            }
            if request.action == .refresh, let id = answer.pane, id == selected || id == companion, panes.contains(where: { $0.id == id }) {
                if output[id] != answer.output { output[id] = answer.output }
                if previews[id] != answer.preview { previews[id] = answer.preview }
            }
            if let error = answer.error { warning = error }
            if request.action != .refresh {
                sending = false
                last = nil
                try await Task.sleep(for: .milliseconds(65))
                continue
            }
            for _ in 0..<(selected == nil ? 16 : companion == nil ? 8 : 4) {
                if pending != nil || focus != selected || second != companion || renderTerminal != request.renderTerminal { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
