import CoreImage.CIFilterBuiltins
import SwiftUI

extension Node {
    var shareable: Bool { isTerminal || ["browser", "window", "editor", "review"].contains(type) }

    var mobileContent: SharedPane.Content? {
        switch type {
        case "browser", "window": .preview
        case "editor": .editor
        case "review": .review
        default: nil
        }
    }
}

@MainActor @Observable
final class MobileSharing {
    let server = MobileServer()
    @ObservationIgnored private weak var host: Workspace?
    @ObservationIgnored private var retry: Task<Void, Never>?
    private(set) var notice: String?
    private(set) var waitingForNetwork = false
    var access = MobileAccess() {
        didSet {
            guard oldValue != access, host?.settings.mobileBookmark != nil,
                  let invitation = server.invitation else { return }
            remember(invitation)
        }
    }

    private func forget() {
        guard let host, let id = host.settings.mobileBookmark else { return }
        host.settings.mobileBookmark = nil
        if !MobileBookmark.remove(id) {
            notice = "Couldn’t remove this pairing from Keychain. This Mac will no longer use it."
        }
    }

    private func remember(_ invite: Pairing) {
        guard let host, host.settings.resumeSharing != false, invite.address != "127.0.0.1" else { return }
        let id = host.settings.mobileBookmark ?? UUID()
        guard MobileBookmark.save(id, invite, access) else {
            forget()
            notice = "Couldn’t save this pairing to Keychain. Sharing will end when YAM quits."
            return
        }
        notice = nil
        if host.settings.mobileBookmark != id { host.settings.mobileBookmark = id }
    }

    func setResume(_ enabled: Bool) {
        host?.settings.resumeSharing = enabled
        if enabled, let invitation = server.invitation { remember(invitation) }
        else { forget() }
    }

    func restore(workspace: Workspace) {
        host = workspace
        guard workspace.settings.resumeSharing != false, let id = workspace.settings.mobileBookmark else { return }
        guard let (invite, saved) = MobileBookmark.load(id) else {
            notice = "Can’t read the saved pairing. Unlock your keychain or start a new pairing."
            return
        }
        access = saved
        waitForNetwork(invite)
    }

    private func waitForNetwork(_ invite: Pairing) {
        guard let host, host.settings.mobileBookmark != nil else { return }
        if let selected = SharingNetwork.available().first(where: { $0.address == invite.address && $0.kind != .simulator }) {
            waitingForNetwork = false
            network = selected
            start(invite.address, workspace: host, resume: invite)
        } else {
            waitingForNetwork = true
            notice = invite.isVPN
                ? "Waiting for the saved VPN address. Open Tailscale and connect, or stop sharing to switch networks."
                : "Waiting for the saved Wi-Fi address. Rejoin that network or stop sharing to pair again."
            retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                self?.waitForNetwork(invite)
            }
        }
    }
    var network = SharingNetwork.choices().first ?? .simulator
    @ObservationIgnored var reviewText = [String: String]()
    private var typing = Set<String>()
    @ObservationIgnored private var history = [String: ProjectService]()
    @ObservationIgnored private var historyExpiry = [String: Task<Void, Never>]()

    private func historyWorker(_ node: Node) -> ProjectService {
        let key = ProjectKey(node), id = node.id
        let worker = history[id].flatMap { $0.key == key ? $0 : nil } ?? ProjectService(key)
        history[id] = worker
        historyExpiry[id]?.cancel()
        historyExpiry[id] = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            self?.history[id] = nil
            self?.historyExpiry[id] = nil
        }
        return worker
    }

    // Keep ANSI parsing and the 32 KiB scrollback scan off the UI thread.
    private nonisolated static func mobileHistory(_ worker: ProjectService, agent: String?) async -> String? {
        guard let raw = try? await worker.request("scrollback").text else { return nil }
        return MobileTerminalText.prepare(raw, agent: agent)
    }

    func retain(_ ids: Set<String>) {
        access.retain(ids)
        if (server.running || waitingForNetwork) && access.subset?.isEmpty == true { stop() }
    }

    func stop(quitting: Bool = false) {
        retry?.cancel()
        retry = nil
        waitingForNetwork = false
        notice = nil
        if !quitting { forget() }
        server.stop()
        historyExpiry.values.forEach { $0.cancel() }
        historyExpiry.removeAll()
        history.removeAll()
    }

    func start(_ address: String, workspace: Workspace, resume: Pairing? = nil) {
        guard access.subset?.isEmpty != true else { return }
        host = workspace
        notice = nil
        if resume == nil { forget() }
        server.start(address: address, resume: resume, ready: { [weak self] invite in
            self?.remember(invite)
        }) { [weak self, weak workspace] request in
            guard let self, let workspace else { return MobileReply(error: "Sharing ended.") }
            return await self.answer(request, workspace)
        }
    }

    static func excerpt(_ text: String) -> String {
        let limit = 32 * 1024
        let prefix = text.utf8.prefix(limit)
        if prefix.endIndex == text.utf8.endIndex { return text }
        return String(decoding: prefix, as: UTF8.self) + "\n… Open on Mac to see the rest."
    }

    private func answer(_ request: MobileRequest, _ workspace: Workspace) async -> MobileReply {
        // Agent discovery and panel order are per host. Avoid rebuilding
        // the same list for every leaf on every video refresh.
        var options = [String: [PanelKind]]()
        func kinds(for host: String) -> [PanelKind]? {
            guard access.allowInput, access.all else { return nil }
            if let cached = options[host] { return cached }
            let kinds = workspace.panelOptions(for: host).compactMap { PanelKind(rawValue: $0.rawValue) }
            options[host] = kinds
            return kinds
        }
        let panes = (workspace.state?.spaces ?? []).flatMap { space in
            space.tabs.flatMap { tab -> [SharedPane] in
                let leaves = tab.root.leaves
                // A tab title can incorporate the names of unshared siblings.
                let complete = access.all && leaves.allSatisfy { $0.shareable && access.contains($0.id) }
                let label = complete ? tab.display : (tab.name.isEmpty ? "Tab" : tab.name)
                return leaves.compactMap { node -> SharedPane? in
                    let placeholder = node.type == "selector" && access.allowInput && access.all && request.nativeText == true
                    guard access.contains(node.id), node.shareable || placeholder else { return nil }
                    let phase = node.isTerminal ? (workspace.connections[node.id]?.phase ?? "connecting") : "ready"
                    return SharedPane(id: node.id, space: space.name, name: node.display,
                        machine: node.machine, phase: phase == "controls" ? "Reconnecting agent controls" : phase,
                        agent: workspace.agents[node.id],
                        alert: node.message.isEmpty ? nil : node.message, input: node.isTerminal && access.allowInput && phase == "ready",
                        spaceID: space.id, symbol: node.symbol, content: node.mobileContent,
                        focusAllowed: access.allowInput,
                        activity: workspace.agents[node.id] == nil ? nil :
                            AgentActivity(message: node.message, category: workspace.agentTasks[node.id]).rawValue,
                        extendedKeys: node.isTerminal, panelKinds: kinds(for: node.machine),
                        closeAllowed: access.allowInput && !placeholder,
                        filesAllowed: node.isTerminal && access.allowInput,
                        scrollback: node.isTerminal, placeholder: placeholder,
                        tabID: tab.id, tabName: label, tabCloseAllowed: complete && access.allowInput)
                }
            }
        }
        let theme = ThemeStore.shared
        var result = MobileReply(panes: panes, appearance: MobileAppearance(
            style: theme.style, dark: theme.dark
        ))
        if request.nativeText == true { result.localKinds = kinds(for: "local") }
        guard let id = request.pane else { return result }
        guard let pane = panes.first(where: { $0.id == id }) else {
            if request.action != .refresh { result.error = "This panel is no longer shared." }
            return result
        }
        result.pane = id
        if request.action == .closeTab {
            guard access.allowInput, access.all, pane.tabCloseAllowed == true, let tabID = request.tabID,
                  pane.tabID == tabID,
                  let tab = workspace.state?.spaces.flatMap(\.tabs).first(where: { $0.id == tabID }),
                  request.tabMembers == tab.root.leaves.map(\.id),
                  tab.root.leaves.allSatisfy({ !typing.contains($0.id) && workspace.editors[$0.id]?.saving != true &&
                      workspace.editors[$0.id]?.dirty != true }),
                  workspace.settings.confirmClose != true else {
                result.error = "The tab changed or needs confirmation. Review it on the Mac before closing."
                return result
            }
            workspace.close(tabID)
            return result
        }
        if request.action == .open || request.action == .close {
            guard let node = workspace.state?.panes.first(where: { $0.id == id }),
                  access.allowInput, !typing.contains(id) else {
                result.error = "Panel controls are unavailable."
                return result
            }
            if request.action == .close {
                guard pane.closeAllowed == true, workspace.editors[id]?.saving != true,
                      workspace.editors[id]?.dirty != true else {
                    result.error = "Finish saving or close this panel on the Mac."
                    return result
                }
                if workspace.settings.confirmClose == true {
                    result.error = "Your Mac requires confirmation. Close this panel there."
                    return result
                }
                workspace.close(id)
                return result
            }
            guard access.all, let kind = request.kind,
                  pane.allows(kind, on: request.destination, in: panes, local: result.localKinds) else {
                result.error = "That panel or machine is no longer available. Check sharing on the Mac."
                return result
            }
            var args = [kind.rawValue]
            if let target = request.destination {
                args += target == "local" ? ["--local"] : ["--ssh", target]
            }
            let value = (request.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard value.utf8.count <= 4096, value.rangeOfCharacter(from: .controlCharacters) == nil else {
                result.error = "Check the address or file name."
                return result
            }
            if kind == .browser && !value.isEmpty {
                guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                      url.host != nil, url.user == nil, url.password == nil else {
                    result.error = "Enter a web address beginning with https:// or http://."
                    return result
                }
                args += ["--value", url.absoluteString]
            }
            if kind == .editor && !value.isEmpty {
                guard !value.hasPrefix("/"), !value.hasPrefix("~"), !value.split(separator: "/").contains("..") else {
                    result.error = "Enter a file path within this project."
                    return result
                }
                args += ["--value", value]
            }
            let before = Set(workspace.state?.panes.map(\.id) ?? [])
            let operation = node.type == "selector" ? "choose" : (request.placement ?? .tab).rawValue
            workspace.create(operation, args, from: id)
            for _ in 0..<25 {
                try? await Task.sleep(for: .milliseconds(20))
                guard access.all, access.allowInput, !Task.isCancelled else { break }
                if let next = workspace.state?.pane, next.shareable,
                   !before.contains(next.id) || (operation == "choose" && next.id == id) {
                    result.opened = next.id
                    break
                }
            }
            if result.opened == nil { result.error = "Check the Mac to see whether the panel opened." }
            return result
        }
        if pane.placeholder == true { return result }
        if request.action == .focus && pane.canFocus { workspace.focus(id) }
        if let content = pane.content {
            guard request.action == .refresh || (request.action == .focus && pane.canFocus) else {
                result.error = "This panel is view only."
                return result
            }
            switch content {
            case .editor:
                if let editor = workspace.editors[id] { result.output = Self.excerpt(editor.text) }
            case .review:
                result.output = reviewText[id]
            case .preview:
                // Clients predating image support only display the text field.
                result.output = "Update YAM Mobile to view browser and app previews."
                if let view = workspace.views[id] {
                    let session = server.invitation?.secret
                    let frame = await MobilePreview.jpeg(from: view)
                    guard session != nil, session == server.invitation?.secret, access.contains(id),
                          workspace.views[id] === view else { return MobileReply() }
                    result.setPreview(frame, for: request)
                }
            }
            return result
        }
        guard let view = workspace.views[id] as? TerminalView else { return result }
        if request.action == .refresh && request.nativeText == true && request.renderTerminal != true,
           let node = workspace.state?.panes.first(where: { $0.id == id && $0.isTerminal }) {
            let session = server.invitation?.secret
            let lines = await Self.mobileHistory(historyWorker(node), agent: pane.agent)
            guard session != nil, session == server.invitation?.secret, access.contains(id),
                  workspace.views[id] === view else { return MobileReply() }
            result.output = lines ?? view.visibleText().map { MobileTerminalText.prepare($0, agent: pane.agent) }
            return result
        }
        if request.action == .refresh && request.renderTerminal == true {
            let session = server.invitation?.secret
            let frame = await MobilePreview.jpeg(from: view)
            guard session != nil, session == server.invitation?.secret, access.contains(id),
                  workspace.views[id] === view else { return MobileReply() }
            result.setPreview(frame, for: request)
        }
        if request.action == .refresh {
            if result.previewDigest == nil {
                result.output = view.visibleText().map { MobileTerminalText.prepare($0, agent: pane.agent) }
            }
            return result
        }
        guard request.action != .focus else { return result }
        guard pane.input, !typing.contains(id) else {
            result.error = "Input is unavailable. Check permissions and connection on the Mac."
            return result
        }
        switch request.action {
        case .refresh, .focus, .open, .close, .closeTab: break
        case .attach:
            guard let file = request.file, let data = file.bytes, data.count == file.size,
                  (1...MobileFile.limit).contains(file.size), pane.filesAllowed == true else {
                result.error = "Select a file up to 8 MB."
                return result
            }
            typing.insert(id)
            defer { typing.remove(id) }
            let session = server.invitation?.secret, start = workspace.connections[id]?.started
            let executable = Paths.executable
            do {
                let paths = try await Task.detached {
                    let item: TerminalImages.Source = file.ext == "image" ? .bytes(data) : .document(data, file.ext)
                    return try TerminalImages.deliver([item], executable: executable, pane: id, host: pane.machine)
                }.value
                guard session != nil, session == server.invitation?.secret, access.allowInput, access.contains(id),
                      workspace.connections[id]?.started == start, workspace.connections[id]?.phase == "ready",
                      workspace.views[id] === view, view.sendLine(paths + " ") else {
                    result.error = "The terminal changed. The path wasn’t inserted."
                    return result
                }
            } catch { result.error = "Couldn’t insert the file. Check the format and host connection." }
        case .key:
            guard let key = request.key else { result.error = "Choose a terminal key."; return result }
            view.sendKey(key)
        case .submit, .paste:
            guard let line = request.text, view.sendLine(line) else {
                result.error = "Send one line of up to 4 KB without control characters."
                return result
            }
            if request.action == .paste { return result }
            // TUIs detect bursts of keystrokes as a paste. Send Return separately.
            let session = server.invitation?.secret
            typing.insert(id)
            defer { typing.remove(id) }
            try? await Task.sleep(for: .milliseconds(120))
            guard session != nil, server.invitation?.secret == session, access.contains(id), access.allowInput,
                  workspace.views[id] === view, workspace.connections[id]?.phase == "ready" else {
                result.error = "Text was entered without pressing Return."
                return result
            }
            view.sendKey(36)
        case .enter: view.sendKey(36)
        case .escape: view.sendKey(53)
        case .up: view.sendKey(126)
        case .down: view.sendKey(125)
        }
        return result
    }
}

@MainActor
private enum TailscaleInstall {
    case app, commandLine, unknown

    static func detect() -> Self {
        let ids = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
        if ids.contains(where: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) {
            return .app
        }
        let paths = ["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale"]
        return paths.contains(where: FileManager.default.isExecutableFile(atPath:)) ? .commandLine : .unknown
    }

    func status(_ networks: [SharingNetwork]) -> String {
        if networks.contains(where: { $0.kind == .tailnet }) {
            return "VPN address available. Verify it against the address in Tailscale."
        }
        switch self {
        case .app: return "Tailscale is installed but no VPN address is active. Open Tailscale, sign in and connect."
        case .commandLine: return "Tailscale CLI found. Start the service and connect to your tailnet, then refresh."
        case .unknown: return "Tailscale wasn’t found. Install it for remote access or use local Wi-Fi."
        }
    }
}

struct MobilePreferences: View {
    @ObservedObject var workspace: Workspace
    @Bindable var sharing: MobileSharing
    @State private var networks = SharingNetwork.choices()
    @State private var installation = TailscaleInstall.detect()
    @State private var reveal = false
    private var server: MobileServer { sharing.server }
    private var available: Set<String> {
        Set((workspace.state?.panes ?? []).filter(\.shareable).map(\.id))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("YAM Mobile", systemImage: "iphone").fontWeight(.semibold)
            if let notice = sharing.notice { Text(notice).foregroundStyle(Ink.amber) }
            if let error = server.error { Text(error).foregroundStyle(.red) }
            if sharing.waitingForNetwork || server.running {
                HStack {
                    if let invite = server.invitation {
                        let selected = networks.first { $0.address == invite.address }
                        Text("\(server.paired) connected · \(selected?.label ?? invite.address):\(String(invite.port))")
                    } else { Text(sharing.waitingForNetwork ? "Waiting for network" : "Starting…") }
                    Spacer()
                    Button("Stop Sharing", role: .destructive) { sharing.stop(); reveal = false }
                }
                if let invite = server.invitation {
                    if invite.isVPN { vpnInstructions }
                    if invite.address != "127.0.0.1" {
                        Toggle("Resume sharing when YAM opens", isOn: Binding(
                            get: { workspace.settings.resumeSharing != false }, set: { sharing.setResume($0) }))
                        Text("Reuses this network, code and access settings. Stop Sharing revokes the code and disables automatic reconnect.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Button(reveal ? "Hide Pairing Code" : "Show Pairing Code") { reveal.toggle() }
                    if reveal {
                        HStack(spacing: 16) {
                            qr(invite.code)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Scan in YAM Mobile on the selected network. Anyone with this code can access shared panels while sharing is on. Stop Sharing revokes the code.").fixedSize(horizontal: false, vertical: true)
                                Button("Copy Pairing Code") {
                                    let board = NSPasteboard.general
                                    board.clearContents()
                                    board.setString(invite.code, forType: .string)
                                    let change = board.changeCount
                                    Task {
                                        try? await Task.sleep(for: .seconds(60))
                                        if board.changeCount == change { board.clearContents() }
                                    }
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Pair over an encrypted connection. Shared panels can show private data, including terminal output, web pages and open files.").fixedSize(horizontal: false, vertical: true)
                HStack {
                    Picker("Network", selection: $sharing.network) {
                        if !networks.contains(sharing.network) {
                            Text(networks.isEmpty ? "No network available" : "Choose a network")
                                .tag(SharingNetwork.simulator)
                        }
                        ForEach(networks, id: \.self) { item in Text(item.label).tag(item) }
                    }.disabled(networks.isEmpty)
                    Button {
                        networks = SharingNetwork.choices()
                        installation = TailscaleInstall.detect()
                        sharing.network = sharing.network.refreshed(in: networks)
                    } label: { Image(systemName: "arrow.clockwise") }
                        .help("Refresh Networks").accessibilityLabel("Refresh Networks")
                    Button("Start Sharing") { sharing.start(sharing.network.address, workspace: workspace) }
                        .disabled(sharing.access.subset?.isEmpty == true || !networks.contains(sharing.network))
                }.onAppear {
                    networks = SharingNetwork.choices()
                    sharing.network = sharing.network.refreshed(in: networks)
                }
                if networks.isEmpty {
                    Label("Connect this Mac to Wi-Fi or Tailscale to pair a phone.", systemImage: "info.circle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(installation.status(networks)).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Link(destination: URL(string: "https://tailscale.com/docs/install")!) {
                        Label("Set up Tailscale", systemImage: "arrow.up.right.square")
                            .foregroundStyle(Ink.blue).padding(.horizontal, 4)
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }.font(.callout)
                if sharing.network.kind == .tailnet {
                    vpnInstructions
                } else {
                    Text("For remote access, install and connect Tailscale on both your phone and Mac. Refresh this list and select the Mac’s Tailscale address.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if workspace.settings.mobileBookmark != nil {
                    Button("Forget Saved Pairing", role: .destructive) { sharing.stop() }
                }
            }
            Toggle("Allow input and focus changes", isOn: $sharing.access.allowInput)
            if sharing.access.allowInput {
                Label("Anyone with the pairing code can run commands in shared terminals, including SSH sessions.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("Share all spaces, including new panels", isOn: Binding(
                get: { sharing.access.all },
                set: { all in
                    sharing.access.shareAll(all, current: available)
                    stopIfEmpty()
                }))
            if !sharing.access.all {
                Text("Only checked panels are shared. New panels start private.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(workspace.state?.spaces ?? []) { space in
                    let panels = space.tabs.flatMap { $0.root.leaves }.filter(\.shareable)
                    if !panels.isEmpty {
                        Text(space.name).fontWeight(.medium)
                        ForEach(panels) { node in
                            Toggle("\(node.display) · \(node.machine)", isOn: Binding(
                                get: { sharing.access.contains(node.id) },
                                set: { enabled in
                                    sharing.access.select(node.id, enabled: enabled, current: available)
                                    stopIfEmpty()
                                }))
                        }
                    }
                }
            }
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                let next = SharingNetwork.choices()
                installation = TailscaleInstall.detect()
                if networks != next {
                    networks = next
                    if !server.running { sharing.network = sharing.network.refreshed(in: next) }
                }
            }
        }
    }

    private var vpnInstructions: some View {
        Label("For Tailscale, install it on both the Mac and phone. Allow the VPN on the phone and connect both to the same tailnet. Verify the Mac’s address in Tailscale. For Wi-Fi only, choose Local network and scan its code.", systemImage: "network")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func stopIfEmpty() {
        if sharing.access.subset?.isEmpty == true { sharing.stop(); reveal = false }
    }

    private func qr(_ code: String) -> some View {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        let image = NSImage(size: .init(width: 180, height: 180))
        if let output = filter.outputImage {
            image.addRepresentation(NSCIImageRep(ciImage: output.transformed(by: .init(scaleX: 5, y: 5))))
        }
        return Image(nsImage: image).interpolation(.none).resizable().frame(width: 164, height: 164)
            .padding(18).background(.white).accessibilityLabel("Private pairing code")
    }
}
