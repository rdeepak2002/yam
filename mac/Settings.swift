import SwiftUI

struct BrowserChoice: Codable {
    let engine: BrowserEngine
    var source: WindowSource?
}

struct WorkspaceLayout: Codable, Equatable {
    let frame: String
    let sidebar: String?
    let width: CGFloat
    let agentListHeight: CGFloat?
    let collapsed: Set<String>
    let zoom: String?
}

struct Settings: Codable {
    var mobileBookmark: UUID?
    var resumeSharing: Bool?
    var confirmSpaceClose: Bool?
    var confirmClose: Bool?
    var agentArguments: [String: String]?
    var resumeTerminalAgents: Bool?
    var agentPanelAccess: AgentPanelAccess?
    var onboardingComplete: Bool?
    var disabledPermissions: Set<Permission>?
    var reviewPermissions: Bool?
    var access: PanelAccess { PanelAccess(disabled: disabledPermissions ?? []) }
    var defaultPanel: String?
    func allows(_ engine: BrowserEngine) -> Bool {
        engine == .webKit || (engine == .chrome ? access.chrome : access.windows)
    }
    var availableBrowser: BrowserEngine {
        let preferred = browser ?? .webKit
        return allows(preferred) ? preferred : .webKit
    }
    func allowsLease(_ lease: SourceLease) -> Bool {
        access.windows && (lease.bundle != Permission.chromeID || access.chrome)
    }
    func allowed(_ pane: Node) -> Bool {
        if pane.type == "window" {
            guard access.windows else { return false }
            if access.chrome { return true }
            let source = pane.appSource
            let names = [pane.launch?.application, source?.bundle, source?.application,
                         pane.source.hasPrefix("app:") ? String(pane.source.dropFirst(4)) : nil]
            return source?.tabID == nil && source?.browserWindow == nil &&
                !names.compactMap { $0 }.contains { BrowserEngine.matching($0) == .chrome }
        }
        return allows(browserEngine(pane.id))
    }
    var panelOrder: [String]?
    var theme: Theme?
    var layout: WorkspaceLayout?
    var leases: [String: SourceLease]?
    var browser: BrowserEngine?
    var browserURL: String?
    var machines: [MachineProfile]?
    var editor: EditorPreference?
    var vim: Bool?
    var vimMappings: String?
    var vimEnabled: Bool { vim == true && editor?.custom != true }
    var selections: [String: NSRange]?
    var reviews: [String: [String: String]]?
    var fileTrees: [String: Bool]?
    var expandedFolders: [String: Set<String>]?
    var notifications: Bool?
    var systemNotifications: Bool?
    var sounds: Bool?
    var browsers: [String: BrowserChoice]?
    func browserEngine(_ id: String) -> BrowserEngine { browsers?[id]?.engine ?? .webKit }
    func embedded(_ node: Node) -> Bool { node.type == "window" || browserEngine(node.id) != .webKit }

    var appShortcuts = true
    var fitApps = true
    var overrides: [String: Bool] = [:]
    var compatibility: [String: Bool]?
    func needsFocus(_ source: WindowSource) -> Bool {
        // Activating Chrome on each click blurs web popovers between clicks.
        // It accepts window-targeted input with YAM still in front.
        if let override = compatibility?[source.bundle] { return override }
        if source.bundle == Permission.chromeID { return false }
        return source.bundle == "org.blenderfoundation.blender" || BrowserEngine.matching(source.bundle) != nil
    }
    private static let url = Paths.root.appendingPathComponent("settings.json")

    func forwardsKeys(_ id: String) -> Bool { overrides[id] ?? appShortcuts }
    @MainActor static func load() -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Settings() }
        if let data = try? Data(contentsOf: url) {
            if let result = try? JSONDecoder().decode(Self.self, from: data) { return result }
            // Older files predate per-application keyboard and fitting preferences.
            if var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                fields.merge(["appShortcuts": true, "fitApps": true, "overrides": [String: Bool]()]) { current, _ in current }
                if let migrated = try? JSONSerialization.data(withJSONObject: fields),
                   let result = try? JSONDecoder().decode(Self.self, from: migrated) { return result }
            }
        }
        // Retain the original even when a future version added an unknown enum case.
        unreadable = true
        return Settings(agentPanelAccess: .off)
    }
    @MainActor private static var unreadable = false
    static func startPage(_ home: String) -> String? {
        let value = home.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "" }
        guard !value.contains(where: \.isWhitespace) else { return nil }
        return ChromeGroup.safeAddress(value.contains("://") ? value : "https://" + value)
    }
    @MainActor func save() throws {
        if Self.unreadable {
            let backup = Paths.root.appendingPathComponent("settings-recovery-\(UUID().uuidString).json")
            try FileManager.default.copyItem(at: Self.url, to: backup)
            Self.unreadable = false
        }
        if !FileManager.default.fileExists(atPath: Paths.root.path) {
            try FileManager.default.createDirectory(at: Paths.root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try JSONEncoder().encode(self).write(to: Self.url, options: .atomic)
    }
}

struct WorkspaceDefaults: View {
    @ObservedObject var workspace: Workspace
    @Binding var home: String
    private var editor: Binding<EditorPreference> {
        Binding(get: { workspace.settings.editor ?? EditorPreference() }, set: { workspace.settings.editor = $0 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            DefaultPanelPicker(workspace: workspace)
            Picker("Browser", selection: Binding(
                get: { workspace.settings.availableBrowser },
                set: { workspace.settings.browser = $0 }
            )) {
                ForEach(BrowserEngine.allCases.filter(workspace.settings.allows), id: \.self) { engine in
                    Text(engine.installed ? engine.label : "\(engine.label) (not installed)")
                        .tag(engine).disabled(!engine.installed)
                }
            }
            HStack {
                Text("Start page")
                TextField(workspace.settings.availableBrowser == .chrome ? "Chrome New Tab page" : "https://www.google.com/", text: $home)
                    .textFieldStyle(.roundedBorder)
            }
            if Settings.startPage(home) == nil {
                Text("Enter an HTTP or HTTPS address without credentials.").foregroundStyle(Ink.amber)
            }
            Text("Leave blank for the default. Restored panels keep the last page you visited.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            Picker("Editor", selection: editor.custom) {
                Text("Built-in editor").tag(false)
                Text("Terminal command (e.g. nvim .)").tag(true)
            }
            if editor.wrappedValue.custom {
                HStack {
                    TextField("Executable", text: editor.program)
                    TextField("Arguments", text: editor.arguments)
                }.textFieldStyle(.roundedBorder)
                Text("Run on the project machine. For example, enter nvim and . to open the directory. Selecting a file replaces the dot or appends its path.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            } else {
                Toggle("Use Vim key bindings", isOn: Binding(get: { workspace.settings.vim == true },
                                                          set: { workspace.settings.vim = $0 }))
                if workspace.settings.vimEnabled { VimPreferences(workspace: workspace) }
            }
        }
    }
}

struct SettingsSheet: View {
    @ObservedObject var workspace: Workspace
    @State private var home = ""
    private var homeURL: String? { Settings.startPage(home) }
    private var editor: Binding<EditorPreference> {
        Binding(get: { workspace.settings.editor ?? EditorPreference() }, set: { workspace.settings.editor = $0 })
    }
    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Settings").font(.title3.weight(.semibold)).padding(9)
                ForEach(Workspace.Section.allCases, id: \.self) { page in
                    ActionRow(icon: page.icon, name: page.rawValue, selected: workspace.settingsSection == page) {
                        workspace.settingsSection = page
                    }
                }
                Spacer()
            }.frame(width: 148).padding(12).background(Ink.chrome)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Text(workspace.settingsSection.rawValue).font(.title3.weight(.semibold)).padding(.leading, 5)
                ScrollView {
                    switch workspace.settingsSection {
                    case .agentLaunch: AgentPreferences(workspace: workspace)
                    case .permissions: PrivacyPreferences(workspace: workspace)
                    case .panels: PanelPreferences(workspace: workspace)
                    case .machines: MachinePreferences(workspace: workspace)
                    case .mobile: MobilePreferences(workspace: workspace, sharing: workspace.mobile)
                    case .appearance: ThemePreferences(workspace: workspace)
                    case .notifications: notifications
                    case .shortcuts: shortcuts
                    case .general: general
                    }
                }.id(workspace.settingsSection)
                Divider()
                HStack {
                    if !editor.wrappedValue.valid || homeURL == nil {
                        Button("Check defaults in General") { workspace.settingsSection = .general }
                            .buttonStyle(.link)
                    }
                    Spacer()
                    Button("Done") { workspace.settingsOpen = false }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!editor.wrappedValue.valid || homeURL == nil)
                }
            }.frame(width: 494).padding(19)
        }.frame(height: 500).background(Ink.base).foregroundStyle(Ink.text)
            .onAppear { home = workspace.settings.browserURL ?? "" }
            .onDisappear {
                if let homeURL { workspace.settings.browserURL = homeURL.isEmpty ? nil : homeURL }
                workspace.settingsSection = .general
            }
    }

    private var notifications: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Agent activity", systemImage: "bell").fontWeight(.medium)
                Toggle("Show notifications", isOn: Binding(get: { workspace.settings.notifications ?? true },
                                                            set: { workspace.settings.notifications = $0 }))
                Toggle("Show in Notification Center", isOn: Binding(
                    get: { workspace.settings.systemNotifications == true },
                    set: { workspace.settings.systemNotifications = $0 }))
                    .disabled(workspace.settings.notifications == false)
                Toggle("Play a sound", isOn: Binding(get: { workspace.settings.sounds ?? true },
                                                     set: { workspace.settings.sounds = $0 }))
                    .disabled(workspace.settings.notifications == false)
                HStack {
                    Button("Preview Request") { workspace.playAlert(done: false) }
                    Button("Preview Completion") { workspace.playAlert(done: true) }
                }.disabled(workspace.settings.notifications == false || workspace.settings.sounds == false)
                Text("Requests for input play an alert. Finished turns play a chime when you’re away from the panel. Banners appear when you’re elsewhere. Pending items stay in the list.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            let items = workspace.state?.attention ?? []
            Text("Pending (\(items.count))").fontWeight(.medium)
            if items.isEmpty {
                Text("You’re all caught up.").foregroundStyle(Ink.muted)
            }
            ForEach(items) { pane in
                Button {
                    workspace.settingsOpen = false
                    workspace.focus(pane.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "bell.fill").foregroundStyle(Ink.amber)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(pane.display) · \(ProjectKey(pane).label)").fontWeight(.semibold)
                            Text(pane.message).font(.callout).foregroundStyle(Ink.muted)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Ink.muted)
                    }.padding(9).background(Ink.chrome, in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain).help("Go to this pane and clear the notification")
            }
        }.padding(5).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 18) {
            shortcutSection("Navigation", [
                ("Previous panel in tab", "⌘["), ("Next panel in tab", "⌘]"),
                ("Switch space", "⌘1–9"), ("Switch tab", "⌥1–9"), ("Zoom panel", "⌘↩"),
                ("Full screen", "⌃⌘F"),
                ("Show Spaces", "⌥⌘B"), ("Search spaces and panels", "⌘P"),
                ("Select browser address", "⌘L")
            ])
            shortcutSection("Spaces, tabs and panels", [
                ("New space", "⌘N"), ("Rename space", "⇧⌘R"), ("Close space", "⇧⌘W"),
                ("New tab", "⌘T"), ("Split right", "⌘D"), ("Split down", "⇧⌘D"),
                ("Choose preset", "Hold ⌥ when creating"), ("Select panel", "↑ ↓  or  J K  then  ↩"),
                ("Close panel", "⌘W")
            ])
            shortcutSection("Project", [
                ("Browser", "⇧⌘B"), ("Editor or file tree", "⇧⌘E"), ("Changes", "⇧⌘G"),
                ("Find in files", "⇧⌘F"),
                ("Go to file", "⇧⌘O")
            ])
            shortcutSection("Editor", [
                ("Save file", "⌘S"), ("Find in file", "⌘F"), ("Indent", "Tab"), ("Unindent", "⇧Tab"),
                ("Undo", "⌘Z"), ("Redo", "⇧⌘Z")
            ])
            if workspace.settings.vimEnabled {
                shortcutSection("Vim", [
                    ("Focus tree or editor", "⌃N"), ("Move five rows", "5j or 5k"),
                    ("Go to row 12", "12G"), ("Open file or toggle folder", "o or ↩"),
                    ("Expand or collapse", "l or h"), ("Insert, visual, normal", "i, v, Esc")
                ])
            }
            shortcutSection("Code intelligence", [
                ("Go to declaration", "⌘B"), ("Find usages", "⌥F7"),
                ("Go to implementation", "⌃⌘B"), ("Go to type declaration", "⌃⌘T"),
                ("Parameter info", "⌃⌘P"), ("Code back and forward", "⌃⌘← or ⌃⌘→"),
                ("Code completion", "⌃Space"), ("Quick documentation", "⌃J")
            ])
        }.padding(5)
    }

    private func shortcutSection(_ title: String, _ keys: [(String, String)]) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).fontWeight(.semibold)
            Divider()
            ForEach(keys, id: \.0) { label, key in
                HStack {
                    Text(label)
                    Spacer()
                    Text(key).fontWeight(.medium).padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Ink.chrome, in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
    }

    private var general: some View {
        VStack(alignment: .leading, spacing: 16) {
            WorkspaceDefaults(workspace: workspace, home: $home)
            Toggle("Confirm before closing a panel or tab",
                   isOn: Binding(get: { workspace.settings.confirmClose ?? false },
                                 set: { workspace.settings.confirmClose = $0 }))
            Toggle("Confirm before closing an entire space",
                   isOn: Binding(get: { workspace.settings.confirmSpaceClose ?? true },
                                 set: { workspace.settings.confirmSpaceClose = $0 }))
            Text("Closing a terminal ends its session once the host is reachable. Quitting YAM keeps open terminals running. Unsaved editor changes always get a warning.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label("Embedded applications", systemImage: "macwindow").fontWeight(.medium)
                Toggle("Send shortcuts to the focused application", isOn: $workspace.settings.appShortcuts)
                Text("Use the gear in a pane header to override this setting. Click another pane to return keyboard control to YAM.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
                Toggle("Resize application windows to fit their panes", isOn: $workspace.settings.fitApps)
                Text("YAM restores the original size and position when you detach a window. Apps may enforce a minimum size.")
                    .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
            }.disabled(!workspace.settings.access.windows)
            Divider()
            MigrationPrompt()
            #if canImport(Sparkle)
            if Updates.available {
                Divider()
                UpdatePreferences()
            }
            #endif
        }.padding(5)
    }
}

struct InputMenu: View {
    let id: String
    @ObservedObject var workspace: Workspace
    var body: some View {
        let forwards = workspace.settings.forwardsKeys(id)
        let source = workspace.state?.panes.first(where: { $0.id == id })?.appSource ?? workspace.settings.browsers?[id]?.source
        let app = source?.application ?? "App"
        Menu {
            Picker("Keyboard shortcuts", selection: Binding(
                get: { workspace.settings.overrides[id] },
                set: { workspace.settings.overrides[id] = $0 }
            )) {
                Text("Follow Settings (currently \(workspace.settings.appShortcuts ? app : "YAM"))").tag(Bool?.none)
                Text("Always use \(app) shortcuts").tag(true as Bool?)
                Text("Always use YAM shortcuts").tag(false as Bool?)
            }.pickerStyle(.inline)
            Divider()
            if let source {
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
