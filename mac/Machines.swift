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
        } && !directory.contains(where: { $0.isNewline || $0 == "\0" })
        && (directory == "~" || directory.hasPrefix("~/") || directory.hasPrefix("/"))
    }
    var arguments: [String] { [kind, "--ssh", host, "--cwd", directory] }
    var caption: String { kind == "shell" ? "Terminal" : kind.capitalized }
}

struct PanelMachinePicker: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    @State private var retry = 0
    @State private var unavailable: String?

    var body: some View {
        let saved = (workspace.settings.machines ?? []).filter(\.valid)
        let connected = Set((workspace.state?.panes ?? []).map(\.machine))
            .subtracting(saved.map(\.host)).subtracting(["local"]).sorted()
        let local = pane.machine == "local"
        let profiles = saved.filter { $0.host == pane.machine }
        let profile = profiles.first { $0.directory == pane.directory } ?? (profiles.count == 1 ? profiles[0] : nil)
        let machine = ProjectKey(pane).label
        Menu {
            Button {
                workspace.targetMachine("local", in: pane)
            } label: {
                Label("Local", systemImage: local ? "checkmark" : "laptopcomputer")
            }
            if !saved.isEmpty {
                Section("Saved SSH connections") {
                    ForEach(saved) { machine in
                        Button {
                            workspace.targetMachine(machine.host, directory: machine.directory, in: pane)
                        } label: {
                            let name = machine.name.isEmpty ? machine.host : "\(machine.name) (\(machine.host))"
                            Label("\(name) · \(machine.directory)", systemImage: machine.id == profile?.id ? "checkmark" : "network")
                        }
                    }
                }
            }
            if !connected.isEmpty {
                Section("Other SSH hosts in use") {
                    ForEach(connected, id: \.self) { host in
                        Button { workspace.targetMachine(host, in: pane) } label: {
                            Label(host, systemImage: host == pane.machine ? "checkmark" : "network")
                        }
                    }
                }
            }
            Divider()
            Button("Manage Machines…") { workspace.showSettings(.machines) }
        } label: {
            Label("Machine · \(machine)", systemImage: local ? "laptopcomputer" : "network")
                .lineLimit(1).truncationMode(.middle)
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel("Machine for this panel")
        .accessibilityValue(ProjectKey(pane).label)
        .help("Choose Local or an SSH machine for this panel")
        .padding(.horizontal, 8).padding(.vertical, 5)
        .task(id: Probe(project: ProjectKey(pane), retry: retry)) {
            unavailable = nil
            let found = await workspace.refreshAgents(on: pane.machine, in: pane)
            if !Task.isCancelled && !found { unavailable = pane.machine }
        }
        if unavailable == pane.machine {
            HStack {
                Text("Couldn’t check remote agents. Check SSH and Python 3.")
                    .fixedSize(horizontal: false, vertical: true)
                Button("Retry") { retry += 1 }.buttonStyle(.link)
            }
            .font(.caption).foregroundStyle(Ink.muted).padding(.horizontal, 8)
        }
    }

    private struct Probe: Equatable {
        let project: ProjectKey
        let retry: Int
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
            if let closing = workspace.state?.closing, !closing.isEmpty {
                Label("Waiting for terminal shutdown", systemImage: "clock")
                    .fontWeight(.semibold)
                Text("Sessions on \(Set(closing.values).sorted().joined(separator: ", ")) may still be running. YAM retries automatically, even after you reopen it.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                Divider()
            }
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
                    Menu {
                        Button("Open in New Tab") { open(machine, "tab") }
                        Button("Split Right") { open(machine, "split") }
                        Button("Split Down") { open(machine, "down") }
                        Button("Open in New Space") { open(machine, "space") }
                    } label: { Label("Connect", systemImage: "play.fill") }
                        .fixedSize().help("Open \(machine.caption) on \(machine.host) in \(machine.directory)")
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
                        ForEach(PanelOption.agents.filter { workspace.installedAgents[draft.host]?.contains($0.rawValue) == true }, id: \.self) { agent in
                            Text(agent.title).tag(agent.rawValue)
                        }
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
            Divider()
            Text("Open panes").fontWeight(.medium)
            let panes = workspace.state?.panes ?? []
            ForEach(Array(Set(panes.map(\.machine))).sorted(), id: \.self) { host in
                Text(host == "local" ? "Local" : host).fontWeight(.medium).foregroundStyle(Ink.muted)
                ForEach(panes.filter { $0.machine == host }) { pane in
                    ActionRow(icon: pane.symbol, name: pane.display, hint: ProjectKey(pane).name,
                              selected: pane.id == workspace.state?.pane.id, source: workspace.source(for: pane)) {
                        workspace.settingsOpen = false
                        workspace.focus(pane.id)
                    }
                }
            }
        }.padding(6).onChange(of: draft.host) {
            status = nil
            if !machines.contains(draft) && workspace.installedAgents[draft.host]?.contains(draft.kind) != true {
                draft.kind = "shell"
            }
        }
    }

    private func open(_ machine: MachineProfile, _ operation: String) {
        workspace.settingsOpen = false
        workspace.create(operation, machine.arguments)
    }

    private func test() {
        let host = draft.host
        let probe = AgentDiscovery.probe
        connecting = true
        status = "Connecting to \(host)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            process.arguments = ["-T", "-oBatchMode=yes", "-oConnectTimeout=8", "--", host,
                                 "bash -lc 'command -v tmux >/dev/null && command -v python3 >/dev/null || exit 42; \(probe)'"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = pipe
            process.standardError = pipe
            let message: String
            var installed: Set<String>?
            do {
                try process.run()
                let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: deadline)
                defer { deadline.cancel() }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                switch process.terminationStatus {
                case 0:
                    installed = AgentDiscovery.parse(data)
                    message = "Connected to \(host). Found tmux, Python 3 and \(installed?.count ?? 0) agent commands."
                case 42: message = "Connected to \(host). Install tmux and Python 3 in the login environment."
                default: message = "Couldn’t connect to \(host). " + String(decoding: data.prefix(400), as: UTF8.self)
                }
            } catch { message = error.localizedDescription }
            let found = installed
            DispatchQueue.main.async {
                if let found { workspace.installedAgents[host] = found }
                connecting = false
                if draft.host == host {
                    if let found, draft.kind != "shell", !found.contains(draft.kind) { draft.kind = "shell" }
                    status = message
                }
            }
        }
    }
}
