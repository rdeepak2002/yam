import Foundation
import Network

@MainActor
private final class TestStore: PairingStore {
    var pairing: Pairing?
    var locked = false
    func load() -> Pairing? { pairing }
    func save(_ value: Pairing) -> Bool { pairing = value; return true }
    func clear() -> Bool {
        guard !locked else { return false }
        pairing = nil
        return true
    }
}

@main @MainActor
struct LinkTests {
    static func wait(until ready: () -> Bool) async throws {
        for _ in 0..<800 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        fatalError("Timed out waiting for mobile connection state")
    }

    static func main() async throws {
        var pacing = PreviewCadence()
        let start = ContinuousClock.now
        precondition(pacing.next(nil, nil, now: start, lowPower: false).delay == .milliseconds(1600))
        pacing.received("game", changed: true, now: start)
        precondition(pacing.next("game", nil, now: start, lowPower: false).delay == .milliseconds(75))
        precondition(pacing.next("game", nil, now: start, lowPower: true).delay == .milliseconds(200))
        precondition(pacing.next("game", "shell", now: start, lowPower: false).id == "shell")
        pacing.received("shell", changed: false, now: start)
        var gamePolls = 0, shellPolls = 0
        var time = start
        for _ in 0..<20 {
            let poll = pacing.next("shell", "game", now: time, lowPower: false)
            time += poll.delay
            if poll.id == "game" { gamePolls += 1 } else { shellPolls += 1 }
            pacing.received(poll.id!, changed: poll.id == "game", now: time)
        }
        precondition(gamePolls >= 16 && shellPolls >= 2)
        let stillTime = time + .seconds(1)
        pacing.received("game", changed: false, now: stillTime)
        precondition(pacing.next("game", nil, now: stillTime, lowPower: false).delay == .milliseconds(500))
        precondition(pacing.next("editor", nil, now: stillTime, lowPower: false).delay == .zero)
        let testVPN = Pairing(address: "100.64.0.1", port: 443, secret: Pairing.newSecret())
        precondition(testVPN.isVPN && !Pairing(address: "100.128.0.1", port: 443, secret: testVPN.secret).isVPN)
        precondition(MobileSession.hint(for: LinkError.timedOut, vpn: true).contains("Tailscale"))
        precondition(MobileSession.hint(for: LinkError.authentication, vpn: true).contains("rejected"))
        // A reachable TCP peer that never answers the handshake must not
        // leave a VPN user staring at a busy indicator indefinitely.
        let plain = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        plain.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let silent = try NWListener(using: plain)
        silent.newConnectionHandler = { peer in
            peer.start(queue: .main)
            peer.receive(minimumIncompleteLength: 65536, maximumLength: 65536) { _, _, _, _ in peer.cancel() }
        }
        silent.start(queue: .main)
        try await wait { (silent.port?.rawValue ?? 0) > 0 }
        for (ip, allowed) in [("192.168.1.8", true), ("10.0.0.4", true), ("172.31.0.1", true),
                              ("172.32.1.2", false), ("100.80.0.2", false), ("127.0.0.1", false),
                              ("203.0.113.2", false)] {
            precondition(Pairing(address: ip, port: 443, secret: testVPN.secret).isPrivateLAN == allowed)
        }
        let stalled = MobileLink(Pairing(address: "127.0.0.1", port: silent.port!.rawValue, secret: testVPN.secret).connect())
        do {
            try await stalled.start(timeout: .milliseconds(400))
            fatalError("A silent server authenticated")
        } catch LinkError.timedOut {}
        silent.cancel()
        var access = MobileAccess()
        precondition(access.all && access.allowInput && access.contains("shell"))
        access.retain([])
        precondition(access.contains("browser"))
        access.shareAll(false, current: ["shell", "browser"])
        precondition(!access.contains("new"))
        access.select("shell", enabled: false, current: [])
        access.retain(["shell", "browser", "new"])
        precondition(access.subset == ["browser"])
        access.retain(["new"])
        precondition(access.subset == [] && !access.all)
        access.allowInput = false
        access.shareAll(true, current: [])
        precondition(access.contains("new") && !access.allowInput)
        let many = (0..<100).map { (i: Int) -> SharedPane in
            let agent: String? = i == 73 ? "Codex" : nil
            let alert: String? = i == 73 ? "Ready" : nil
            return SharedPane(id: String(i), space: "Studio", name: "Run \(i)", machine: "Builder",
                              phase: "ready", agent: agent, alert: alert, input: true, spaceID: String(i % 4))
        }
        let groups = SharedSpace.sections(many)
        precondition(groups.map(\.id) == ["0", "1", "2", "3"])
        precondition(groups.allSatisfy { $0.panes.count == 25 } && groups[1].panes.last?.id == "97")
        var finished = many[0], secondPane = many[1]
        secondPane.spaceID = finished.group
        finished.alert = "Claude Code finished its turn"
        finished.activity = "Done"
        secondPane.alert = finished.alert
        finished.tabID = "tab-a"
        secondPane.tabID = "tab-b"
        finished.tabName = "Hangar"
        let sidebarPair = [finished, secondPane]
        precondition(SharedSpace.sections(sidebarPair).first?.tabs.count == 2)
        precondition(SharedSpace.sections(sidebarPair, matching: "Hangar").first?.panes.count == 1)
        precondition(PanelSelection(sidebarPair, selected: finished.id).siblings.count == 1)
        for style in Style.allCases {
            let light = Palette.builtIn(style, dark: false)
            let dark = Palette.builtIn(style, dark: true)
            precondition(light.isPromptFill(0x3C3C3C) && !dark.isPromptFill(0x3C3C3C))
            precondition(dark.isPromptFill(0xEFEFEF) && !light.isPromptFill(0xEFEFEF))
            precondition(!light.isPromptFill(0x730022) && !light.isPromptFill(nil))
        }
        let offline = MobileSession(credentials: TestStore())
        offline.tryDemo()
        precondition(offline.selected == DemoWorkspace.review)
        precondition(offline.panes.allSatisfy { $0.alert == nil })
        offline.select("mix")
        offline.select(DemoWorkspace.review)
        precondition(offline.send(.down, to: DemoWorkspace.review))
        precondition(offline.panes.allSatisfy { $0.alert == nil })
        precondition(offline.text(for: DemoWorkspace.review).contains("› Show the changes"))
        offline.exitDemo()

        var inbox = CompletionInbox()
        let read = inbox.update(sidebarPair, viewing: finished.id)
        precondition(read[0].alert == nil && read[1].alert != nil)
        let revisit = inbox.update(sidebarPair, viewing: secondPane.id)
        precondition(revisit.allSatisfy { $0.alert == nil })
        _ = inbox.update([], viewing: nil)
        let again = inbox.update(sidebarPair, viewing: secondPane.id)
        precondition(again[0].alert != nil)
        finished.activity = "Needs action"
        finished.alert = "Allow this operation?"
        let actionable = inbox.update([finished], viewing: finished.id)
        precondition(actionable.first?.alert != nil)
        let matching = SharedSpace.sections(many, matching: "builder CODEX", alertsOnly: true)
        precondition(matching.flatMap(\.panes) == [many[73]])
        precondition(SharedSpace.sections(many, matching: "Run 74", alertsOnly: true).isEmpty)
        let selection = PanelSelection(many, selected: "99")
        precondition(selection.active == many.last)
        precondition(selection.siblings == groups[3].panes)
        precondition(selection.visible(paired: true, companion: "95") == [many[95], many[99]])
        // All four spaces have the same display name. Never borrow a panel from another one.
        precondition(selection.visible(paired: true, companion: "97") == [many[3], many[99]])
        precondition(selection.visible(paired: false, companion: "95") == [many[99]])
        precondition(PanelSelection(many, selected: "gone").visible(paired: true, companion: "95").isEmpty)
        precondition(PanelSelection([many[99]], selected: "99").visible(paired: true, companion: "99") == [many[99]])
        func caption(_ name: String, agent: String? = "Claude Code") -> String {
            SharedPane(id: "p", space: "Studio", name: name, machine: "local",
                       phase: "ready", agent: agent, alert: nil, input: true).panelName
        }
        precondition(caption("✳ Claude Code") == "Claude Code")
        precondition(caption("✳\u{fe0f}  Review tests") == "Review tests")
        precondition(caption("✻ Fix ✱ rendering") == "Fix ✱ rendering")
        precondition(caption("✳ Custom", agent: nil) == "✳ Custom")
        precondition(caption("✳star project") == "✳star project")
        precondition(SharingNetwork.kind(interface: "utun12", ip: "100.64.0.1") == .tailnet)
        precondition(SharingNetwork.kind(interface: "utun0", ip: "100.127.255.254") == .tailnet)
        precondition(SharingNetwork.kind(interface: "utun0", ip: "100.128.0.1") == nil)
        precondition(SharingNetwork.kind(interface: "en0", ip: "100.64.0.1") == nil)
        precondition(SharingNetwork.kind(interface: "en1", ip: "192.168.2.1") == .lan)
        precondition(SharingNetwork.kind(interface: "en0", ip: "8.8.8.8") == nil)
        let lan = SharingNetwork(address: "192.168.1.2", kind: .lan)
        let vpn = SharingNetwork(address: "100.64.0.5", kind: .tailnet)
        precondition(SharingNetwork.choices(from: [.simulator], environment: [:]).isEmpty)
        precondition(SharingNetwork.choices(from: [lan, .simulator, vpn], environment: [:]) == [lan, vpn])
        precondition(SharingNetwork.choices(from: [.simulator],
            environment: ["YAM_SHOW_IOS_SIMULATOR": "1"]) == [.simulator])
        precondition(vpn.refreshed(in: [lan, .simulator, vpn]) == vpn)
        precondition(vpn.refreshed(in: [lan, .simulator]) == .simulator)
        let anotherVPN = SharingNetwork(address: "100.64.0.7", kind: .tailnet)
        precondition(vpn.refreshed(in: [anotherVPN, .simulator]) == .simulator)
        precondition(SharingNetwork.simulator.refreshed(in: [lan, .simulator]) == .simulator)
        let legacy = #"{"panes":[{"id":"t","space":"S","name":"T","machine":"local","phase":"ready","input":false}]}"#
        let old = try JSONDecoder().decode(MobileReply.self, from: Data(legacy.utf8))
        precondition(old.appearance == nil && old.panes.first?.symbol == nil)
        precondition(old.panes[0].content == nil && !old.panes[0].canFocus && old.preview == nil)
        precondition(old.panes[0].extendedKeys == nil)
        let stroke = TerminalKey(key: .tab, shift: true)
        let encoded = try JSONEncoder().encode(MobileRequest(action: .key, pane: "studio", key: stroke))
        let decoded = try JSONDecoder().decode(MobileRequest.self, from: encoded)
        precondition(decoded.key == stroke && decoded.action == .key)
        let invalidKey = #"{"key":"command","control":false,"alt":false,"shift":false}"#
        precondition((try? JSONDecoder().decode(TerminalKey.self, from: Data(invalidKey.utf8))) == nil)
        let browser = SharedPane(id: "web", space: "Studio", name: "Browser", machine: "local",
                                phase: "ready", agent: nil, alert: nil, input: false,
                                content: .preview, focusAllowed: true)
        let frame = Data(repeating: 255, count: 104 * 1024)
        var source = browser
        source.panelKinds = [.shell, .editor, .browser]
        let remote = SharedPane(id: "r1", space: "Lab", name: "SSH", machine: "builder",
                                phase: "ready", agent: nil, alert: nil, input: true,
                                panelKinds: [.shell, .codex, .browser])
        let shared = [source, remote]
        let local = source.panelKinds
        precondition(source.allows(.codex, on: "builder", in: shared, local: local))
        precondition(remote.allows(.editor, on: "local", in: [remote], local: local))
        precondition(!remote.allows(.browser, on: "builder", in: shared, local: local))
        precondition(!source.allows(.codex, on: "local", in: shared, local: local))
        precondition(!source.allows(.shell, on: "builder", in: [source], local: local))
        precondition(!browser.allows(.shell, on: "builder", in: shared, local: local))
        for invalid in ["", "other", "-oProxyCommand", "builder ", "LOCAL"] {
            precondition(!source.allows(.shell, on: invalid, in: shared, local: local))
        }
        precondition(source.allows(.shell, on: nil, in: shared, local: nil))
        precondition(!source.allows(.shell, on: "builder", in: shared, local: nil))
        let layout = PanelArrangement.automatic
        precondition(layout.stack(width: 594, height: 428, ratios: [3.22, 3.69]))
        precondition(!layout.stack(width: 594, height: 428, ratios: [0.75, 0.9]))
        precondition(!layout.stack(width: 594, height: 138, ratios: [3.22, 3.69]))
        precondition(!layout.stack(width: 594, height: 428, ratios: [3.22]))
        precondition(PanelArrangement.rows.stack(width: 594, height: 428, ratios: []))
        precondition(!PanelArrangement.columns.stack(width: 594, height: 428, ratios: [3, 3]))
        let request = MobileRequest(action: .refresh, pane: "web")
        var firstFrame = MobileReply(panes: [browser], pane: "web")
        firstFrame.setPreview(frame, for: request)
        precondition(firstFrame.preview == frame && firstFrame.previewDigest != nil)
        let repeatRequest = MobileRequest(action: .refresh, pane: "web", knownPreview: firstFrame.previewDigest)
        var still = MobileReply(panes: [browser], pane: "web")
        still.setPreview(frame, for: repeatRequest)
        precondition(still.preview == nil && still.previewUnchanged == true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let fullBytes = try encoder.encode(firstFrame).count
        let idleBytes = try encoder.encode(still).count
        precondition(idleBytes < 512 && fullBytes > 140_000)
        print("Preview reply bytes, full and unchanged", fullBytes, idleBytes)
        var changed = MobileReply(panes: [browser], pane: "web")
        changed.setPreview(Data([0, 1]), for: repeatRequest)
        precondition(changed.preview != nil && changed.previewUnchanged != true)
        let pane = SharedPane(id: "studio", space: "Audio", name: "Review", machine: "local",
                              phase: "ready", agent: "Codex", alert: nil, input: false, symbol: "hexagon")
        let server = MobileServer()
        server.start(address: "0.0.0.0") { _ in fatalError() }
        precondition(!server.running && server.error != nil)
        var requests = 0
        let busy: [SharedPane] = many.map {
            SharedPane(id: $0.id, space: $0.space, name: $0.name, machine: $0.machine, phase: $0.phase,
                       agent: "Codex", alert: String(repeating: "Log 🎹\n", count: 140), input: true,
                       spaceID: $0.spaceID, activity: "working", extendedKeys: true)
        } + [browser]
        server.start(address: "127.0.0.1") { request in
            requests += 1
            if request.pane == "escape" {
                let special = SharedPane(id: "escape", space: "Lab", name: "Build", machine: "local",
                                         phase: "ready", agent: "Codex",
                                         alert: String(repeating: "\u{1b}", count: 32 * 1024), input: true)
                return MobileReply(panes: busy + [special], pane: special.id, preview: request.text == "busy" ? frame : nil)
            }
            if request.text == "busy" || request.text == "idle" {
                return MobileReply(panes: busy, pane: request.pane, preview: request.text == "busy" ? frame : nil)
            }
            if request.text == "huge" || (request.pane == "studio" && request.action == .enter) {
                let huge = (0..<2_000).map { i in
                    SharedPane(id: "p\(i)", space: "Lab", name: "Task \(i)", machine: "remote",
                               phase: "ready", agent: "Codex", alert: "Review changes", input: true)
                }
                return MobileReply(panes: huge + [pane], pane: request.pane)
            }
            if request.action == .attach {
                guard let file = request.file, file.ext == "swift", file.size == MobileFile.chunk * 3 + 11,
                      file.bytes == Data(repeating: 65, count: file.size) else { fatalError("Truncated document") }
                return MobileReply(pane: request.pane, output: "Received")
            }
            if request.pane == "web" {
                return MobileReply(panes: many + [browser], pane: "web", preview: frame)
            }
            return MobileReply(panes: [pane], pane: request.pane, output: request.text,
                               appearance: MobileAppearance(style: .vscode, dark: requests == 2))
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
        // Slow, incomplete connections can't crowd out the real paired phone.
        let waiting = (0..<4).map { _ in
            let link = NWConnection(host: "127.0.0.1", port: .init(rawValue: invitation.port)!, using: .tcp)
            link.start(queue: .main)
            return link
        }
        defer { waiting.forEach { $0.cancel() } }
        try await wait { waiting.allSatisfy { if case .ready = $0.state { true } else { false } } }
        let message = String(repeating: "🎹", count: 10_000)
        for dark in [false, true] {
            let link = MobileLink(invitation.connect())
            defer { link.close() }
            try await link.start()
            try await link.send(MobileRequest(action: .refresh, pane: "studio", text: message))
            let result = try await link.receive(MobileReply.self)
            precondition(result.appearance == MobileAppearance(style: .vscode, dark: dark))
            precondition(result.panes == [pane])
            precondition(result.pane == "studio" && result.output == message)
        }
        precondition(requests == 2)
        let live = MobileLink(invitation.connect())
        try await live.start()
        let document = Data(repeating: 65, count: MobileFile.chunk * 3 + 11)
        let item = MobileFile(ext: "swift", size: document.count, bytes: document)
        try await live.sendRequest(MobileRequest(action: .attach, pane: "studio", file: item))
        let uploaded = try await live.receive(MobileReply.self)
        precondition(uploaded.output == "Received")
        try await live.send(MobileRequest(action: .refresh, pane: "web"))
        let updated = try await live.receive(MobileReply.self)
        precondition(updated.panes == many + [browser] && updated.preview == frame)
        precondition(updated.panes.last?.canFocus == true && updated.panes.last?.input == false)
        try await live.send(MobileRequest(action: .refresh, pane: "web", text: "busy"))
        let loaded = try await live.receive(MobileReply.self)
        precondition(loaded.panes.map(\.id) == busy.map(\.id) && loaded.preview == frame)
        precondition(loaded.panes.first?.alert?.hasSuffix("…") == true)
        precondition(loaded.panes.first?.alert?.contains("\u{fffd}") == false)
        let originalSize = try encoder.encode(MobileReply(panes: busy, pane: "web", preview: frame)).count
        let compactSize = try encoder.encode(loaded).count
        precondition(originalSize > 256 * 1024 && compactSize < 256 * 1024)
        print("Busy workspace bytes, original and compact", originalSize, compactSize)
        try await live.send(MobileRequest(action: .refresh, pane: "web", text: "idle"))
        let idle = try await live.receive(MobileReply.self)
        precondition(idle.panes == loaded.panes)
        // A wide display alternates refreshes. Neither open message should
        // collapse back to the sidebar excerpt as its neighbor is refreshed.
        var pair: [SharedPane] = []
        for (index, action) in [(99, "busy"), (95, "busy"), (99, "idle"), (95, "busy")] {
            try await live.send(MobileRequest(action: .refresh, pane: busy[index].id, text: action))
            let visible = try await live.receive(MobileReply.self)
            precondition(visible.panes.count == busy.count && visible.panes[index] == busy[index],
                         "Lost the full alert on the panel being read")
            if !pair.isEmpty { precondition(visible.panes == pair) }
            if index == 95 { pair = visible.panes }
        }
        precondition(pair[99] == busy[99] && pair[95] == busy[95] && pair[0] != busy[0])
        try await live.send(MobileRequest(action: .refresh, pane: "web", text: "idle"))
        let switched = try await live.receive(MobileReply.self)
        precondition(switched.panes[99] != busy[99] && switched.panes[95] == busy[95])
        // JSON escapes can expand the alert by 6x. Fit it without dropping
        // panels or letting the message jump in length on the next idle poll.
        try await live.send(MobileRequest(action: .refresh, pane: "escape", text: "busy"))
        let escaped = try await live.receive(MobileReply.self)
        precondition(escaped.panes.count == busy.count + 1 && escaped.preview == frame)
        precondition((escaped.panes.last?.alert?.count ?? 0) > 200)
        try await live.send(MobileRequest(action: .refresh, pane: "escape"))
        let unchanged = try await live.receive(MobileReply.self)
        precondition(unchanged.panes == escaped.panes)
        try await live.send(MobileRequest(action: .enter, pane: "studio"))
        let limited = try await live.receive(MobileReply.self)
        precondition(limited.panes.count > 100 && limited.panes.last == pane)
        precondition(limited.error != nil && limited.pane == "studio")
        for id in ["p1999", "studio"] {
            try await live.send(MobileRequest(action: .refresh, pane: id, text: "huge"))
            let split = try await live.receive(MobileReply.self)
            precondition(split.panes.suffix(2).map(\.id) == ["p1999", "studio"])
            precondition(Set(split.panes.map(\.id)).count == split.panes.count)
        }
        try await live.send(MobileRequest(action: .refresh, pane: "studio", text: message))
        let resumed = try await live.receive(MobileReply.self)
        precondition(resumed.output == message && resumed.panes == [pane] && resumed.error == nil)
        server.stop()
        do {
            try await live.send(MobileRequest(action: .enter))
            _ = try await live.receive(MobileReply.self)
            fatalError("Revoked link accepted a command")
        } catch { live.close() }
        precondition(requests == 17 && server.paired == 0)
        // A quit Mac invalidates the saved invitation. Retry cancels the
        // backoff immediately, and a new code works without deleting the old
        // credential until the replacement has authenticated.
        let saved = TestStore()
        saved.pairing = invitation
        let phone = MobileSession(credentials: saved)
        phone.reconnect()
        try await wait { phone.retryIn != nil }
        let first = phone.attempt
        phone.reconnect()
        precondition(phone.retryIn == nil)
        try await wait { phone.attempt > first && phone.retryIn != nil }
        precondition(!phone.connected && !phone.connectionHint.isEmpty)
        phone.pair("invalid")
        precondition(saved.load()?.code == invitation.code && phone.warning != nil)
        phone.warning = nil
        var inputs = 0
        var reused = 0
        var motion = 0
        let shell = SharedPane(id: "shell", space: "Audio", name: "Shell", machine: "local",
                               phase: "ready", agent: nil, alert: nil, input: true, panelKinds: PanelKind.allCases)
        let builder = SharedPane(id: "build", space: "Audio", name: "Build", machine: "builder",
                                 phase: "ready", agent: nil, input: true, panelKinds: PanelKind.allCases)
        var opened: [MobileRequest] = []
        server.start(address: "127.0.0.1") { request in
            if request.action == .open {
                opened.append(request)
            } else if request.action != .refresh {
                precondition(request.pane == "shell" && [.up, .paste, .submit].contains(request.action))
                inputs += 1
            }
            var reply = MobileReply(panes: [pane, browser, shell, builder], pane: request.pane)
            reply.localKinds = shell.panelKinds
            if request.action == .paste { reply.error = "Input is unavailable." }
            if request.pane == "web" {
                var image = frame
                if motion > 0 { image[0] = UInt8(truncatingIfNeeded: motion); motion += 1 }
                reply.setPreview(image, for: request)
                if reply.previewUnchanged == true { reused += 1 }
            } else {
                reply.output = "New connection"
            }
            return reply
        }
        try await wait { server.invitation != nil }
        guard let next = server.invitation else { fatalError() }
        phone.pair(next.code)
        try await wait { phone.connected && phone.text(for: pane.id) == "New connection" }
        precondition(saved.load()?.code == next.code && phone.attempt == 0 && phone.retryIn == nil)
        phone.watch("web")
        try await wait { reused > 0 }
        precondition(phone.previews["web"] == frame)
        motion = 1
        try await wait { motion > 1 }
        let motionStart = ContinuousClock.now
        try await wait { motion >= 14 }
        print("12 changing 104 KiB preview replies beside a terminal over loopback in", ContinuousClock.now - motionStart)
        motion = 0
        phone.watch(nil)
        precondition(phone.previews.isEmpty)
        phone.watch("web")
        try await wait { phone.previews["web"] == frame }
        phone.watch(nil)
        phone.select(shell.id)
        try await wait { phone.text(for: shell.id) == "New connection" }
        precondition(phone.send(.up, to: shell.id))
        precondition(!phone.send(.up, to: shell.id))
        try await wait { !phone.sending && inputs == 1 }
        var draft = "test"
        precondition(phone.send(.paste, to: shell.id, text: draft) { draft = "" })
        try await wait { !phone.sending && inputs == 2 }
        precondition(draft == "test" && phone.warning == "Input is unavailable.")
        precondition(phone.send(.submit, to: shell.id, text: draft) { draft = "" })
        precondition(draft == "test")
        try await wait { !phone.sending && inputs == 3 }
        precondition(draft.isEmpty)
        // Check the request received by the TLS peer, including the originating
        // panel. A local UI selection alone cannot prove it was sent correctly.
        for host in ["local", "builder"] {
            for kind in PanelKind.allCases {
                let value = kind == .browser ? "https://example.org/" : kind == .editor ? "src/main.swift" : ""
                for layout in PanelPlacement.allCases {
                    let count = opened.count
                    let sent = phone.send(.open, to: shell.id, text: value, kind: kind,
                                          placement: layout, destination: host)
                    if host == "builder" && kind == .browser {
                        precondition(!sent && opened.count == count)
                        continue
                    }
                    precondition(sent)
                    try await wait { !phone.sending && opened.count == count + 1 }
                    let received = opened[count]
                    precondition(received.pane == shell.id && received.destination == host)
                    precondition(received.placement == layout && received.kind == kind && received.text == value)
                }
            }
        }
        precondition(!phone.send(.open, to: shell.id, kind: .shell, destination: "removed"))
        precondition(!phone.send(.open, to: builder.id, kind: .shell, destination: "local"))
        print("Verified", opened.count, "panel requests across all mobile kinds, layouts and eligible hosts")
        phone.suspend()
        precondition(phone.previews.isEmpty && phone.panes.isEmpty && phone.text(for: shell.id).isEmpty)
        phone.reconnect()
        try await wait { phone.connected }
        saved.locked = true
        precondition(!phone.unpair() && phone.paired)
        saved.locked = false
        precondition(phone.unpair() && !phone.paired && !phone.connected)
        precondition(!MobileSession(credentials: saved).paired && phone.selected == nil)
        try await wait { server.paired == 0 }
        precondition(inputs == 3)
        server.stop()
        // A saved pairing must restore the identical TLS identity and port.
        // Never bind another network when the saved one is unavailable.
        server.start(address: "127.0.0.1", resume: testVPN) { _ in fatalError() }
        precondition(!server.running && server.error != nil)
        server.start(address: next.address, resume: next) { _ in MobileReply(panes: [shell]) }
        try await wait { server.invitation != nil || !server.running }
        precondition(server.invitation?.code == next.code, server.error ?? "Unexpected pairing change")
        let prior = MobileLink(next.connect())
        try await prior.start()
        try await prior.sendRequest(MobileRequest(action: .refresh))
        let afterRestart = try await prior.receive(MobileReply.self)
        precondition(afterRestart.panes == [shell])
        prior.close()
        server.stop()
        print("Retry, same-address restart, replace pairing, background recovery and unpair passed.")
        print("Mobile TLS pairing, wrong-key rejection, framing, reconnect and revocation passed.")
    }
}
