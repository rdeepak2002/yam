import SwiftUI

struct PresetSheet: View {
    @ObservedObject var workspace: Workspace
    let operation: String
    @State private var host = ""
    @State private var cwd = ""
    @State private var value = ""
    @State private var resume = ""
    @State private var kind = "shell"
    @State private var local = false
    @State private var name = ""
    private let options = [
        ("shell", "Terminal", "terminal"), ("codex", "Codex", "hexagon"),
        ("claude", "Claude Code", "sun.max"), ("pi", "Pi", "pi"),
        ("command", "Custom Command", "chevron.left.forwardslash.chevron.right"),
        ("browser", "Browser", "globe")
    ]
    private var machine: String {
        if !host.isEmpty { return host }
        return local ? "local" : workspace.state?.pane.machine ?? "local"
    }
    private var title: String {
        switch operation {
        case "choose": "Choose Preset"
        case "tab": "New Tab"
        case "down": "Split Down"
        case "remote": "Connect via SSH"
        case "space": "New Space"
        default: "Split Right"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.title3.weight(.semibold))
            HStack(alignment: .top, spacing: 15) {
                VStack(spacing: 2) {
                    ForEach(options.filter {
                        guard operation != "remote" || $0.0 != "browser" else { return false }
                        return !["codex", "claude", "pi"].contains($0.0) || workspace.installedAgents[machine]?.contains($0.0) == true
                    }, id: \.0) { entry in
                        ActionRow(icon: entry.2, name: entry.1, selected: kind == entry.0) { kind = entry.0 }
                    }
                    if operation != "remote" && workspace.settings.access.windows {
                        ActionRow(icon: "macwindow", name: "Attach Window…") { workspace.chooser = "attach-" + operation }
                    }
                }.frame(width: 174)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    Text(operation == "space" ? "Space name" : "Display name")
                    TextField("Automatic", text: $name)
                    if kind == "browser" {
                        Text("Address")
                        TextField("https://", text: $value)
                    } else {
                        if let machines = workspace.settings.machines, !machines.isEmpty {
                            Menu("Use Saved Connection") {
                                ForEach(machines) { machine in
                                    Button(machine.label) {
                                        host = machine.host
                                        cwd = machine.directory
                                        kind = machine.kind
                                        local = false
                                    }
                                }
                            }
                        }
                        Text("SSH host or alias")
                        TextField(operation == "remote" ? "user@host" : (local ? "Local" : workspace.state?.pane.machine ?? "Local"), text: $host)
                        if workspace.state?.pane.machine != "local" && operation != "remote" {
                            Toggle("Run locally", isOn: $local).disabled(!host.isEmpty)
                        }
                        Text("Working directory")
                        TextField("Inherit from pane", text: $cwd)
                        if kind == "command" {
                            Text("Launch command")
                            TextField("Command", text: $value)
                            Text("Resume command")
                            TextField("Use launch command", text: $resume)
                        }
                    }
                }.textFieldStyle(.roundedBorder).frame(width: 280)
            }
            HStack {
                Spacer()
                Button("Cancel") { workspace.chooser = nil }.keyboardShortcut(.cancelAction)
                Button(title) { create() }.keyboardShortcut(.defaultAction)
                    .disabled((operation == "remote" && host.isEmpty) || (kind == "command" && value.isEmpty))
            }
        }.task(id: machine) {
            if ["codex", "claude", "pi"].contains(kind), workspace.installedAgents[machine]?.contains(kind) != true { kind = "shell" }
            await workspace.refreshAgents(on: machine)
        }.padding(22).fixedSize().background(Ink.chrome).foregroundStyle(Ink.text)
    }
    private func create() {
        var args = [kind]
        if !name.isEmpty { args += ["--name", name] }
        if kind != "browser" {
            if !host.isEmpty { args += ["--ssh", host] }
            else if local { args.append("--local") }
            if !cwd.isEmpty { args += ["--cwd", cwd] }
        }
        if kind == "command" && !resume.isEmpty { args += ["--resume", resume] }
        if ["command", "browser"].contains(kind) && !value.isEmpty { args += ["--value", value] }
        workspace.create(operation == "remote" ? "split" : operation, args)
    }
}
