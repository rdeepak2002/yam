import SwiftUI

enum AgentDiscovery {
    static func local() -> Set<String> {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
        return Set(PanelOption.agents.map(\.rawValue).filter { name in
            paths.contains { FileManager.default.isExecutableFile(atPath: String($0) + "/" + name) }
        })
    }

    static let probe = "for agent in codex claude pi; do type -P \"$agent\" >/dev/null && echo \"yam-agent:$agent\"; done; exit 0"
    static func parse(_ output: Data) -> Set<String> {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n")
        return Set(PanelOption.agents.map(\.rawValue).filter { name in lines.contains { $0 == "yam-agent:" + name } })
    }
}

extension Workspace {
    var knownAgents: Set<String> { installedAgents.values.reduce(into: Set<String>()) { $0.formUnion($1) } }

    @discardableResult
    func refreshAgents(on host: String, in panel: Node? = nil) async -> Bool {
        if host == "local" {
            installedAgents[host] = AgentDiscovery.local()
            return true
        }
        guard let node = panel ?? state?.panes.first(where: { $0.machine == host }),
              node.machine == host else { return false }
        let result = try? await ProjectService(ProjectKey(node)).request("agents")
        guard !Task.isCancelled, let agents = result?.agents else { return false }
        installedAgents[host] = Set(agents)
        return true
    }
}

struct AgentPreferences: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Panels in the same space", selection: Binding(
                get: { workspace.settings.agentPanelAccess ?? .control },
                set: { workspace.settings.agentPanelAccess = $0 })) {
                Text("Off").tag(AgentPanelAccess.off)
                Text("Screenshots only").tag(AgentPanelAccess.view)
                Text("Screenshots and browser control").tag(AgentPanelAccess.control)
            }
            Text("Local and SSH sessions can request images of open panels across tabs in their space. Browser control lets them click, type and submit forms in WebKit. Keep sensitive work in a separate space.")
                .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Divider()
            Toggle("Resume agents started in Terminal", isOn: Binding(
                get: { workspace.settings.resumeTerminalAgents ?? true },
                set: { workspace.settings.resumeTerminalAgents = $0 }))
            Text("In new Bash and Zsh sessions, typing codex, claude or pi connects the agent to YAM and enables recovery. Aliases and commands with arguments keep their usual behavior. Use command codex to skip YAM for one launch.")
                .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Launch arguments").fontWeight(.semibold)
            Text("These flags apply to agent presets on this Mac and over SSH. Quote values that contain spaces. Terminal commands use their own options.")
                .fixedSize(horizontal: false, vertical: true)
            ForEach(PanelOption.agents.filter { workspace.knownAgents.contains($0.rawValue) }, id: \.self) { option in
                VStack(alignment: .leading, spacing: 6) {
                    Label(option.title, systemImage: option.icon).fontWeight(.medium)
                    TextField("Optional flags", text: Binding(
                        get: { workspace.settings.agentArguments?[option.rawValue] ?? "" },
                        set: { value in
                            var saved = workspace.settings.agentArguments ?? [:]
                            saved[option.rawValue] = value.isEmpty ? nil : value
                            workspace.settings.agentArguments = saved
                        })).textFieldStyle(.roundedBorder).font(.system(.body, design: .monospaced))
                }
            }
            if workspace.knownAgents.isEmpty {
                Text("No supported agent commands detected. Install an agent or test a connection in Machines.")
            }
            Label("Flags may disable approval or sandbox protections. Avoid credentials here. These settings are stored on disk and sent to the selected host.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
            Button("Check Installed Agents") {
                Task {
                    for host in Set((workspace.state?.panes.map(\.machine) ?? []) + ["local"]) {
                        await workspace.refreshAgents(on: host)
                    }
                }
            }
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
    }
}
