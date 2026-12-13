import SwiftUI

struct Settings: Codable {
    var appShortcuts = true
    var fitApps = true
    var chromeIntegration: Bool?
    var overrides: [String: Bool] = [:]
    var compatibility: [String: Bool]?
    func needsFocus(_ source: WindowSource) -> Bool {
        compatibility?[source.bundle] ?? ["org.blenderfoundation.blender", "com.google.Chrome"].contains(source.bundle)
    }
    private static let url = Paths.root.appendingPathComponent("settings.json")

    func forwardsKeys(_ id: String) -> Bool { overrides[id] ?? appShortcuts }
    static func load() -> Self {
        guard let data = try? Data(contentsOf: url), let result = try? JSONDecoder().decode(Self.self, from: data)
        else { return Settings() }
        return result
    }
    func save() throws {
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

struct SettingsSheet: View {
    @ObservedObject var workspace: Workspace
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Settings").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 12) {
                Label("Embedded applications", systemImage: "macwindow").fontWeight(.medium)
                Toggle("Send shortcuts to the focused application", isOn: $workspace.settings.appShortcuts)
                Text("Use the keyboard menu in a pane to override this setting. Click another pane to return keyboard control to YAM.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("Resize application windows to fit their panes", isOn: $workspace.settings.fitApps)
                Text("YAM restores the original size and position when you detach a window. Apps may enforce a minimum size.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Done") { workspace.settingsOpen = false }.keyboardShortcut(.defaultAction)
            }
        }.frame(width: 430).padding(22).background(Ink.chrome).foregroundStyle(Ink.text)
    }
}

struct InputMenu: View {
    let id: String
    @ObservedObject var workspace: Workspace
    var body: some View {
        let forwards = workspace.settings.forwardsKeys(id)
        Menu {
            Picker("Keyboard shortcuts", selection: Binding(
                get: { workspace.settings.overrides[id] },
                set: { workspace.settings.overrides[id] = $0 }
            )) {
                Text("Use default (\(workspace.settings.appShortcuts ? "App" : "YAM"))").tag(Bool?.none)
                Text("Send shortcuts to app").tag(true as Bool?)
                Text("Use YAM shortcuts").tag(false as Bool?)
            }.pickerStyle(.inline)
            Divider()
            if let source = workspace.state?.panes.first(where: { $0.id == id })?.appSource {
                Toggle("Native focus for \(source.application)", isOn: Binding(
                    get: { workspace.settings.needsFocus(source) },
                    set: { value in
                        var map = workspace.settings.compatibility ?? [:]
                        map[source.bundle] = value
                        workspace.settings.compatibility = map
                    }))
            }
            Button("Show Original Window") { (workspace.views[id] as? EmbeddedWindow)?.showOriginal() }
            Button("Settings…") { workspace.settingsOpen = true }
        } label: {
            Image(systemName: "keyboard").foregroundStyle(forwards ? Ink.accent : Ink.muted)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(forwards ? "Shortcuts go to the app" : "YAM shortcuts enabled")
    }
}
