import SwiftUI

enum PanelOption: String, CaseIterable {
    case shell, browser, editor, review, codex, claude, pi, window, preset

    static let agents: [Self] = [.codex, .claude, .pi]
    static let hotKeys = Array("1234567890abcdefghilmnopqrstuvwxyz").map(String.init)
    var title: String {
        switch self {
        case .shell: "Terminal"
        case .browser: "Browser"
        case .editor: "Editor"
        case .review: "Changes (Diff)"
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .pi: "Pi"
        case .window: "Window or Chrome Tab…"
        case .preset: "More Presets…"
        }
    }

    var icon: String {
        switch self {
        case .shell: "terminal"
        case .browser: "globe"
        case .editor: "doc.text"
        case .review: "arrow.triangle.branch"
        case .codex: "hexagon"
        case .claude: "sun.max"
        case .pi: "pi"
        case .window: "macwindow"
        case .preset: "slider.horizontal.3"
        }
    }
}

extension Settings {
    var options: [PanelOption] {
        // Keep the user's order on upgrade. Append any new entries once.
        var seen = Set<PanelOption>()
        let saved = (panelOrder ?? []).compactMap(PanelOption.init(rawValue:))
        return (saved + PanelOption.allCases).filter { seen.insert($0).inserted }
    }
}

extension Workspace {
    func panelOptions(for host: String) -> [PanelOption] {
        settings.options.filter { option in
            if option == .window { return settings.access.windows }
            return !PanelOption.agents.contains(option) || installedAgents[host]?.contains(option.rawValue) == true
        }
    }

    func targetMachine(_ host: String, directory: String? = nil, in pane: Node) {
        guard pane.type == "selector" else { return }
        if openingReview?.pane == pane.id { openingReview = nil }
        selectorChoices[pane.id] = nil
        send(["--from", pane.id, "target", host] + (directory.map { ["--cwd", $0] } ?? []))
    }

    func selectPanel(_ option: PanelOption, in pane: Node) {
        switch option {
        case .review:
            openReview(from: pane)
        case .window, .preset:
            chooserTarget = pane.id
            chooser = option == .window ? "attach-choose" : "choose"
        default:
            send(["--from", pane.id, "choose", option.rawValue])
        }
    }

    func handlePanelKey(_ key: String, code: UInt16, in pane: Node) -> Bool {
        let items = panelOptions(for: pane.machine)
        if let index = PanelOption.hotKeys.firstIndex(of: key), items.indices.contains(index) {
            selectPanel(items[index], in: pane)
            return true
        }
        let selected = selectorChoices[pane.id].flatMap { items.contains($0) ? $0 : nil } ?? items[0]
        if code == 36 || code == 76 {
            selectPanel(selected, in: pane)
            return true
        }
        let offset: Int
        if code == 125 || key == "j" { offset = 1 }
        else if code == 126 || key == "k" { offset = -1 }
        else { return false }
        let index = items.firstIndex(of: selected) ?? 0
        selectorChoices[pane.id] = items[(index + offset + items.count) % items.count]
        return true
    }
}

struct PanelSelector: View {
    @ObservedObject var workspace: Workspace
    let paneID: String
    init(workspace: Workspace, pane: Node) {
        self.workspace = workspace
        paneID = pane.id
    }

    var body: some View {
        if let pane = workspace.state?.panes.first(where: { $0.id == paneID }) {
            choices(pane)
        }
    }

    private func choices(_ pane: Node) -> some View {
        let options = workspace.panelOptions(for: pane.machine)
        let choice = workspace.selectorChoices[pane.id].flatMap { options.contains($0) ? $0 : nil } ?? options[0]
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text("Choose a panel").font(.headline)
                        Spacer()
                        ToolButton("slider.horizontal.3", "Customize Panel Order") { workspace.showSettings(.panels) }
                    }.padding(.horizontal, 8)
                    PanelMachinePicker(workspace: workspace, pane: pane)
                    HStack(spacing: 6) {
                        let directory = pane.machine == "local"
                            ? (pane.directory as NSString).abbreviatingWithTildeInPath : pane.directory
                        Label(directory, systemImage: "folder").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(Ink.muted).help(ProjectKey(pane).label + " · " + pane.directory)
                        Spacer(minLength: 0)
                        Button("Change…") { workspace.openFolder(ProjectKey(pane)) }
                            .buttonStyle(.link).help("Change folder for this panel")
                    }.font(.callout).padding(.horizontal, 8).padding(.bottom, 7)
                    ForEach(Array(options.enumerated()), id: \.element) { index, option in
                        let selected = choice == option
                        let title = option == .window && !workspace.settings.access.chrome ? "Attach Window…" : option.title
                        let macOnly = pane.machine != "local" && (option == .window || option == .browser)
                        ActionRow(icon: option.icon, name: macOnly ? title + " · Local" : title, hint: (selected ? "↩   " : "") + PanelOption.hotKeys[index],
                                  selected: selected, color: selected ? Ink.accent : Ink.muted) {
                            workspace.selectPanel(option, in: pane)
                        }.id(option)
                    }
                    Divider().padding(.vertical, 7)
                    Text("↑ ↓  or  J K  to move     ↩  or number to open")
                        .font(.caption).foregroundStyle(Ink.muted).padding(.horizontal, 8)
                }.padding(12).frame(maxWidth: 315).frame(maxWidth: .infinity)
            }.defaultScrollAnchor(.center, for: .alignment)
                .onChange(of: choice) { proxy.scrollTo(choice) }
        }
        .font(.system(size: 13)).foregroundStyle(Ink.text).background(Ink.base)
    }
}

struct TerminalTools: View {
    @ObservedObject var workspace: Workspace
    let node: Node

    var body: some View {
        ForEach([PanelOption.browser, .editor, .review], id: \.self) { option in
            let hint = option == .browser ? "B" : option == .editor ? "E" : "G"
            ToolButton(option.icon, "Switch to \(option.title)  ⇧⌘\(hint) · Keep terminal open", size: 22) {
                workspace.selectPanel(option, in: node)
            }
        }
    }
}

struct DefaultPanelPicker: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        Picker("New panels", selection: Binding(get: { workspace.settings.defaultPanel ?? "selector" },
                                                set: { workspace.settings.defaultPanel = $0 })) {
            Text("Panel selector").tag("selector")
            ForEach(workspace.panelOptions(for: "local").filter { ![.window, .preset, .review].contains($0) }, id: \.self) { option in
                Text(option.title).tag(option.rawValue)
            }
        }
    }
}

struct PanelPreferences: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let options = workspace.settings.options.filter {
            if $0 == .window { return workspace.settings.access.windows }
            return !PanelOption.agents.contains($0) || workspace.knownAgents.contains($0.rawValue)
        }
        VStack(alignment: .leading, spacing: 9) {
            DefaultPanelPicker(workspace: workspace)
            Text("Applies to new spaces, tabs and splits. Hold Option with a creation shortcut to choose a preset instead.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Text("Selector order").fontWeight(.medium)
                Spacer()
                Button("Reset Order") {
                    workspace.settings.panelOrder = nil
                    workspace.selectorChoices.removeAll()
                }.disabled(workspace.settings.options == PanelOption.allCases)
            }
            ForEach(Array(options.enumerated()), id: \.element) { index, item in
                HStack {
                    Image(systemName: item.icon).frame(width: 21).foregroundStyle(Ink.muted)
                    Text(item == .window && !workspace.settings.access.chrome ? "Attach Window…" : item.title)
                    Spacer()
                    if index == 0 { Text("Selected first").font(.caption).foregroundStyle(Ink.muted) }
                    ForEach([-1, 1], id: \.self) { delta in
                        let direction = delta < 0 ? "up" : "down"
                        let available = options.indices.contains(index + delta)
                        ToolButton("chevron." + direction, "Move \(item.title) \(direction)", size: 22) {
                            var updated = workspace.settings.options
                            guard let a = updated.firstIndex(of: item), let b = updated.firstIndex(of: options[index + delta]) else { return }
                            updated.swapAt(a, b)
                            workspace.settings.panelOrder = updated.map(\.rawValue)
                            workspace.selectorChoices.removeAll()
                        }.disabled(!available).opacity(available ? 1 : 0.25)
                    }
                }
            }
        }.padding(5)
    }
}
