import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor @Observable
final class MobileSharing {
    let server = MobileServer()
    var selected = Set<String>()
    var allowInput = false
    private var typing = Set<String>()

    func retain(_ ids: Set<String>) {
        guard !selected.isSubset(of: ids) else { return }
        selected.formIntersection(ids)
        if selected.isEmpty { stop() }
    }

    func stop() {
        server.stop()
        allowInput = false
        selected.removeAll()
    }

    func start(_ address: String, workspace: Workspace) {
        guard !selected.isEmpty else { return }
        server.start(address: address) { [weak self, weak workspace] request in
            guard let self, let workspace else { return MobileReply(error: "Sharing ended.") }
            return await self.answer(request, workspace)
        }
    }

    private func answer(_ request: MobileRequest, _ workspace: Workspace) async -> MobileReply {
        let panes = (workspace.state?.spaces ?? []).flatMap { space in
            space.tabs.flatMap { $0.root.leaves }.compactMap { node -> SharedPane? in
                guard selected.contains(node.id), node.isTerminal else { return nil }
                let phase = workspace.connections[node.id]?.phase ?? "connecting"
                return SharedPane(id: node.id, space: space.name, name: node.display,
                    machine: node.machine, phase: phase, agent: workspace.agents[node.id],
                    alert: node.message.isEmpty ? nil : node.message, input: allowInput && phase == "ready",
                    spaceID: space.id)
            }
        }
        var result = MobileReply(panes: panes)
        guard let id = request.pane else { return result }
        guard let pane = panes.first(where: { $0.id == id }),
              let view = workspace.views[id] as? TerminalView else {
            result.error = "This terminal is no longer shared."
            return result
        }
        result.pane = id
        result.output = view.visibleText()
        guard request.action != .refresh else { return result }
        guard pane.input, !typing.contains(id) else {
            result.error = "Input is unavailable. Check permissions and connection on the Mac."
            return result
        }
        switch request.action {
        case .refresh: break
        case .focus: workspace.focus(id)
        case .submit:
            guard let line = request.text, view.sendLine(line) else {
                result.error = "Send one line of up to 4 KB without control characters."
                return result
            }
            // TUIs detect bursts of keystrokes as a paste. Send Return separately.
            let session = server.invitation?.secret
            typing.insert(id)
            defer { typing.remove(id) }
            try? await Task.sleep(for: .milliseconds(120))
            guard session != nil, server.invitation?.secret == session, selected.contains(id), allowInput,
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

private func addresses() -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0 else { return [] }
    defer { freeifaddrs(head) }
    var result = [String]()
    var current = head
    while let item = current?.pointee {
        current = item.ifa_next
        guard let address = item.ifa_addr, address.pointee.sa_family == AF_INET,
              String(cString: item.ifa_name).hasPrefix("en") else { continue }
        var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        if getnameinfo(address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
                       nil, 0, NI_NUMERICHOST) == 0 {
            let ip = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let octets = ip.split(separator: ".").compactMap { Int($0) }
            if octets.count == 4, octets[0] == 10 || octets.starts(with: [192, 168])
                || (octets[0] == 172 && (16...31).contains(octets[1])) { result.append(ip) }
        }
    }
    return result
}

struct MobilePreferences: View {
    @ObservedObject var workspace: Workspace
    @Bindable var sharing: MobileSharing
    @State private var interfaces = addresses() + ["127.0.0.1"]
    @State private var address = ""
    @State private var reveal = false
    private var server: MobileServer { sharing.server }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("YAM Mobile", systemImage: "iphone").fontWeight(.semibold)
            if server.running {
                HStack {
                    Text(server.invitation == nil ? "Starting…" : "\(server.paired) connected · \(server.invitation?.address ?? "")")
                    Spacer()
                    Button("Stop Sharing", role: .destructive) { sharing.stop(); reveal = false }
                }
                if let invite = server.invitation {
                    Button(reveal ? "Hide Pairing Code" : "Show Pairing Code") { reveal.toggle() }
                    if reveal {
                        HStack(spacing: 16) {
                            qr(invite.code)
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Scan in YAM Mobile on the same network. Anyone with this code can access the selected terminals until you stop sharing or quit YAM.").fixedSize(horizontal: false, vertical: true)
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
                Text("Choose terminals to share over an encrypted local connection. The phone can read their visible text, including any secrets.").fixedSize(horizontal: false, vertical: true)
                HStack {
                    Picker("Network", selection: $address) {
                        ForEach(interfaces, id: \.self) { ip in
                            Text(ip == "127.0.0.1" ? "This Mac · iOS Simulator" : ip).tag(ip)
                        }
                    }
                    Button("Start Sharing") { sharing.start(address, workspace: workspace) }
                        .disabled(sharing.selected.isEmpty || address.isEmpty)
                }.onAppear { address = interfaces.first ?? "" }
                if let error = server.error { Text(error).foregroundStyle(.red) }
            }
            Toggle("Allow input and focus changes", isOn: $sharing.allowInput)
            Text("Input lets a paired device run commands in every shared terminal, including SSH sessions.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ForEach(workspace.state?.spaces ?? []) { space in
                let terminals = space.tabs.flatMap { $0.root.leaves }.filter(\.isTerminal)
                if !terminals.isEmpty {
                    Text(space.name).fontWeight(.medium)
                    ForEach(terminals) { node in
                        Toggle("\(node.display) · \(node.machine)", isOn: Binding(
                            get: { sharing.selected.contains(node.id) },
                            set: { enabled in
                                if enabled { sharing.selected.insert(node.id) }
                                else { sharing.selected.remove(node.id) }
                                if sharing.selected.isEmpty { sharing.stop(); reveal = false }
                            }))
                    }
                }
            }
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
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
