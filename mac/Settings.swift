import SwiftUI

struct BrowserChoice: Codable {
    let engine: BrowserEngine
    var source: WindowSource?
}

struct WorkspaceLayout: Codable, Equatable {
    let frame: String
    let sidebar: String?
    let width: CGFloat
    let collapsed: Set<String>
    let zoom: String?
    let minimums: [String: CGSize]
}

struct Settings: Codable {
    var theme: Theme?
    var layout: WorkspaceLayout?
    var leases: [String: SourceLease]?
    var browser: BrowserEngine?
    var browserURL: String?
    var machines: [MachineProfile]?
    var editor: EditorPreference?
    var selections: [String: NSRange]?
    var reviews: [String: [String: String]]?
    var expandedFolders: [String: Set<String>]?
    var notifications: Bool?
    var sounds: Bool?
    var browsers: [String: BrowserChoice]?
    func browserEngine(_ id: String) -> BrowserEngine { browsers?[id]?.engine ?? .webKit }
    func embedded(_ node: Node) -> Bool { node.type == "window" || browserEngine(node.id) != .webKit }

    var appShortcuts = true
    var fitApps = true
    var overrides: [String: Bool] = [:]
    var compatibility: [String: Bool]?
    func needsFocus(_ source: WindowSource) -> Bool {
        compatibility?[source.bundle] ?? (source.bundle == "org.blenderfoundation.blender" || BrowserEngine.matching(source.bundle) != nil)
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
    @State private var home = ""
    private var homeURL: String? {
        let value = home.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "" }
        guard !value.contains(where: \.isWhitespace) else { return nil }
        return ChromeGroup.safeAddress(value.contains("://") ? value : "https://" + value)
    }
    private var editor: Binding<EditorPreference> {
        Binding(get: { workspace.settings.editor ?? EditorPreference() }, set: { workspace.settings.editor = $0 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Settings").font(.title3.weight(.semibold))
                Spacer()
                Picker("Section", selection: $workspace.settingsSection) {
                    Text("General").tag(Workspace.Section.general)
                    Text("Appearance").tag(Workspace.Section.appearance)
                    Text("Machines").tag(Workspace.Section.machines)
                    Text("Mobile").tag(Workspace.Section.mobile)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ScrollView {
                switch workspace.settingsSection {
                case .machines: MachinePreferences(workspace: workspace)
                case .mobile: MobilePreferences(workspace: workspace, sharing: workspace.mobile)
                case .appearance: ThemePreferences(workspace: workspace)
                case .general: general
                }
            }.id(workspace.settingsSection).frame(height: 418)
            HStack {
                Spacer()
                Button("Done") {
                    workspace.settings.browserURL = homeURL == "" ? nil : homeURL
                    workspace.settingsOpen = false
                }.keyboardShortcut(.defaultAction)
                    .disabled(!editor.wrappedValue.valid || homeURL == nil)
            }
        }.frame(width: 475).padding(22).background(Ink.chrome).foregroundStyle(Ink.text)
            .onAppear { home = workspace.settings.browserURL ?? "" }
            .onDisappear { workspace.settingsSection = .general }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Defaults", systemImage: "slider.horizontal.3").fontWeight(.medium)
                Picker("Browser", selection: Binding(
                    get: { workspace.settings.browser ?? .webKit },
                    set: { workspace.settings.browser = $0 }
                )) {
                    ForEach(BrowserEngine.allCases, id: \.self) { engine in
                        Text(engine.installed ? engine.label : "\(engine.label) (not installed)")
                            .tag(engine).disabled(!engine.installed)
                    }
                }
                HStack {
                    Text("Start page")
                    TextField("Default browser URL (optional)", text: $home)
                        .textFieldStyle(.roundedBorder)
                }
                if homeURL == nil {
                    Text("Enter an HTTP or HTTPS address without credentials.").foregroundStyle(Ink.amber)
                }
                Text("Used for new panes without a URL. Agent previews and restored pages keep their own addresses.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                Picker("Editor", selection: editor.custom) {
                    Text("Built-in editor").tag(false)
                    Text("Terminal command").tag(true)
                }
                if editor.wrappedValue.custom {
                    HStack {
                        TextField("Executable", text: editor.program)
                        TextField("Arguments", text: editor.arguments)
                    }.textFieldStyle(.roundedBorder)
                    Text("Run on the project machine. For example, enter nvim and . to open the directory. Selecting a file replaces the dot or appends its path.")
                        .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                Label("Agent activity", systemImage: "bell").fontWeight(.medium)
                Toggle("Show notifications", isOn: Binding(get: { workspace.settings.notifications ?? true },
                                                            set: { workspace.settings.notifications = $0 }))
                Toggle("Play a sound", isOn: Binding(get: { workspace.settings.sounds ?? true },
                                                     set: { workspace.settings.sounds = $0 }))
                    .disabled(workspace.settings.notifications == false)
                Text("Get a banner and Dock badge for completed turns and requests for input. Pending items stay in the Notifications list.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label("Embedded applications", systemImage: "macwindow").fontWeight(.medium)
                Toggle("Send shortcuts to the focused application", isOn: $workspace.settings.appShortcuts)
                Text("Use the gear in a pane header to override this setting. Click another pane to return keyboard control to YAM.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("Resize application windows to fit their panes", isOn: $workspace.settings.fitApps)
                Text("YAM restores the original size and position when you detach a window. Apps may enforce a minimum size.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            #if canImport(Sparkle)
            Divider()
            UpdatePreferences()
            #endif
        }.padding(5)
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
            if let source = workspace.state?.panes.first(where: { $0.id == id })?.appSource ?? workspace.settings.browsers?[id]?.source {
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
            Image(systemName: "gearshape").foregroundStyle(Ink.muted)
                .frame(width: 20, height: 22).accessibilityLabel("Pane Settings")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help(forwards ? "Pane Settings · Shortcuts go to the app" : "Pane Settings · YAM shortcuts enabled")
    }
}
