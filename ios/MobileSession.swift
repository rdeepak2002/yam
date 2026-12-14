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
        clear()
        var fields = query
        fields[kSecValueData as String] = Data(pairing.code.utf8)
        fields[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(fields as CFDictionary, nil) == errSecSuccess
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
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
    private(set) var output = ""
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
        output = examples.output(for: DemoWorkspace.review)
        connected = true
        status = "Offline demo"
    }

    func exitDemo() {
        guard demonstrating else { return }
        demo = nil
        selected = nil
        output = ""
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
        output = ""
        worker?.cancel()
        worker = nil
        link?.close()
        link = nil
        connected = false
        if sending { warning = "Delivery is uncertain. Check the terminal before sending again." }
        sending = false
        pending = nil
    }

    func forget() {
        suspend()
        Credential.clear()
        pairing = nil
        appearance = .initial
        selected = nil
        output = ""
        panes = []
        warning = nil
    }

    func select(_ id: String) {
        guard selected != id, panes.contains(where: { $0.id == id }) else { return }
        output = demo?.output(for: id) ?? ""
        selected = id
    }

    @discardableResult
    func send(_ action: MobileRequest.Action, to id: String, text: String? = nil) -> Bool {
        guard connected, !sending, selected == id, panes.contains(where: { $0.id == id && $0.input }) else { return false }
        if demonstrating {
            demo?.apply(action, to: id, text: text)
            panes = demo?.panes ?? []
            output = demo?.output(for: id) ?? ""
            return true
        }
        pending = MobileRequest(action: action, pane: id, text: text)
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
                    output = ""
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
        while !Task.isCancelled {
            let request = pending ?? MobileRequest(action: .refresh, pane: selected)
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
                output = ""
            }
            if selected == nil {
                selected = (panes.first { $0.alert != nil } ?? panes.first)?.id
            }
            if let selected, answer.pane == selected, let body = answer.output, output != body { output = body }
            if let error = answer.error { warning = error }
            if request.action != .refresh { sending = false }
            for _ in 0..<(selected == nil ? 16 : 8) {
                if pending != nil || request.pane != selected { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
    }
}
