import SwiftUI

/// A bookmark for new sessions. Identity files, ports, proxy jumps and host
/// key verification stay in OpenSSH configuration on the Mac.
struct MachineProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = ""
    var host = ""
    var directory = "~"
    var kind = "shell"

    var label: String { name.isEmpty ? host : name }
    var valid: Bool {
        !host.isEmpty && host != "local" && !host.hasPrefix("-") &&
        host.utf8.allSatisfy { byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) ||
            ".-_@".utf8.contains(byte)
        } && (directory == "~" || directory.hasPrefix("~/") || directory.hasPrefix("/"))
    }
    var arguments: [String] { [kind, "--ssh", host, "--cwd", directory] }
    var caption: String { kind == "shell" ? "Terminal" : kind.capitalized }
}

struct MachineList: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        if let machines = workspace.settings.machines, !machines.isEmpty {
            Text("Saved connections").foregroundStyle(Ink.muted).font(.callout).padding(8)
            ForEach(machines) { machine in
                ActionRow(icon: "network", name: machine.label, hint: machine.caption, color: Ink.accent) {
                    workspace.create("tab", machine.arguments)
                }.help("Open \(machine.caption) on \(machine.host) in \(machine.directory)")
                    .contextMenu {
                        Button("Open in New Tab") { workspace.create("tab", machine.arguments) }
                        Button("Split Right") { workspace.create("split", machine.arguments) }
                        Button("Split Down") { workspace.create("down", machine.arguments) }
                        Button("Open in New Space") { workspace.create("space", machine.arguments) }
                    }
            }
        }
        ActionRow(icon: "gearshape", name: "Configure Machines…") {
            workspace.settingsSection = .machines
            workspace.settingsOpen = true
        }
        Divider().padding(.vertical, 7)
    }
}

struct MachinePreferences: View {
    @ObservedObject var workspace: Workspace
    @State private var draft = MachineProfile()
    @State private var status: String?
    @State private var connecting = false
    private var machines: [MachineProfile] { workspace.settings.machines ?? [] }
    private var editing: Bool { machines.contains { $0.id == draft.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SSH connections").fontWeight(.semibold)
            Text("Use an SSH alias or user@host. YAM uses your Mac’s OpenSSH keys, ports and network settings. Saving a profile leaves running sessions unchanged.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            ForEach(machines) { machine in
                HStack {
                    ActionRow(icon: "network", name: machine.label, hint: machine.host,
                              selected: machine.id == draft.id, color: Ink.accent) {
                        draft = machine
                        status = nil
                    }
                    ToolButton("trash", "Remove Saved Connection") {
                        workspace.settings.machines = machines.filter { $0.id != machine.id }
                        if machine.id == draft.id { draft = MachineProfile() }
                        status = nil
                    }
                }
            }
            Divider()
            Text(editing ? "Edit connection" : "New connection").fontWeight(.medium)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                GridRow { Text("Name"); TextField("Optional display name", text: $draft.name) }
                GridRow { Text("SSH destination"); TextField("Alias or user@host", text: $draft.host) }
                GridRow { Text("Start folder"); TextField("~/projects", text: $draft.directory) }
                GridRow {
                    Text("Session")
                    Picker("Session", selection: $draft.kind) {
                        Text("Terminal").tag("shell")
                        Text("Codex").tag("codex")
                        Text("Claude Code").tag("claude")
                        Text("Pi").tag("pi")
                    }.labelsHidden()
                }
            }.textFieldStyle(.roundedBorder)
            if !draft.host.isEmpty && !draft.valid {
                Text("Check the SSH destination and use a full folder path or ~.").foregroundStyle(Ink.amber)
            }
            HStack {
                Button("Test Connection") { test() }.disabled(!draft.valid || connecting)
                if connecting { ProgressView().controlSize(.small) }
                Spacer()
                if editing { Button("New") { draft = MachineProfile() } }
                Button(editing ? "Save Changes" : "Add Machine") {
                    var list = machines
                    if let i = list.firstIndex(where: { $0.id == draft.id }) { list[i] = draft }
                    else { list.append(draft) }
                    workspace.settings.machines = list
                    draft = MachineProfile()
                }.disabled(!draft.valid || connecting)
            }
            if let status { Text(status).font(.callout).foregroundStyle(Ink.muted).textSelection(.enabled) }
        }.padding(6).onChange(of: draft) { status = nil }
    }

    private func test() {
        let host = draft.host
        connecting = true
        status = "Connecting to \(host)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", "-oBatchMode=yes", "-oConnectTimeout=8", "--", host,
                                 "bash -lc 'command -v tmux >/dev/null && command -v python3 >/dev/null || exit 42'"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = pipe
            let message: String
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                switch process.terminationStatus {
                case 0: message = "Connected to \(host). Found tmux and Python 3."
                case 42: message = "Connected to \(host). Install tmux and Python 3 in the login environment."
                default: message = "Couldn’t connect to \(host). " + String(decoding: data.prefix(400), as: UTF8.self)
                }
            } catch { message = error.localizedDescription }
            DispatchQueue.main.async {
                connecting = false
                if draft.host == host { status = message }
            }
        }
    }
}
