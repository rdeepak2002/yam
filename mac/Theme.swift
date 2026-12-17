import SwiftUI
import CoreText

enum Appearance: String, CaseIterable, Codable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var native: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

struct Theme: Equatable, Codable {
    var style: Style = .intellij
    var appearance: Appearance = .light
    var script: ThemeScript?
    var autoUpdate: Bool?
    var useCustom: Bool?
    var active: ThemeScript? { useCustom == false ? nil : script }
    var resolvedAppearance: Appearance {
        guard let active else { return appearance }
        let quest = active.publisher == .whisker || active.path == "builtin:skyport" || active.path == ThemeScript.whisker.path
        return quest ? .dark : appearance
    }

    var baseStyle: Style { active == nil ? style : .intellij }

    mutating func select(_ next: ThemeScript?) {
        if script != next { autoUpdate = false }
        script = next
        useCustom = next != nil
    }
}

extension Palette {
    var terminal: String {
        func hex(_ value: Int) -> String { String(format: "%06x", value) }
        var lines = ["background = \(hex(base))", "foreground = \(hex(text))", "cursor-color = \(hex(accent))",
                     "selection-background = \(hex(selected))", "selection-foreground = \(hex(text))"]
        lines += ansi.enumerated().map { "palette = \($0.offset)=#\(hex($0.element))" }
        return lines.joined(separator: "\n") + "\n"
    }
}

@MainActor @Observable
final class ThemeStore {
    static let shared = ThemeStore()
    private(set) var style = Style.intellij
    private(set) var dark = true
    private var iconNight: Bool?
    private(set) var systemDark = true
    private(set) var opacity = 1.0
    private(set) var font: String?
    private(set) var monospace: String?

    // Keep the bundled OFL face local to YAM. Scripts select a name, never
    // supply executable font data or cause system-wide installation.
    private static let registerPixelFace: Void = {
        if let url = Bundle.main.url(forResource: "Galmuri9", withExtension: "ttf") {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    private static func installed(_ name: String?, fixed: Bool = false) -> String? {
        if name == "Galmuri9" { _ = registerPixelFace }
        guard let name, name.range(of: #"\A[A-Za-z0-9 ._-]{1,72}\z"#, options: .regularExpression) != nil,
              let font = NSFont(name: name, size: 13), !fixed || font.isFixedPitch else { return nil }
        return font.fontName
    }
    private(set) var palette = Palette.builtIn(.intellij, dark: true)

    func apply(_ theme: Theme, to workspace: Workspace) {
        let data = workspace.themeRunner.scene?.data
        systemDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let night = data?.appearance == "dark" || (data?.appearance != "light" && systemDark)
        let base = Palette.builtIn(theme.baseStyle, dark: night)
        let next = data?.applying(to: base) ?? base
        let alpha = data?.wallpaper == nil ? 1 : max(0.35, min(1, data?.opacity ?? 0.8))
        let face = Self.installed(data?.font)
        let code = Self.installed(data?.monospace, fixed: true)
        guard iconNight != night || next != palette || style != theme.baseStyle || dark != night ||
              alpha != opacity || face != font || code != monospace else { return }
        style = theme.baseStyle
        if iconNight != night {
            if let url = Bundle.main.url(forResource: night ? "ShellSprout-dark" : "ShellSprout", withExtension: "icns"),
               let icon = NSImage(contentsOf: url) {
                NSApp.applicationIconImage = icon
                iconNight = night
            }
        }
        dark = night
        opacity = alpha
        font = face
        monospace = code
        palette = next
        workspace.window?.backgroundColor = NSColor(Ink.chrome)
        for case let panel as EmbeddedWindow in workspace.views.values { panel.updateTheme() }
        if workspace.state != nil { TerminalEngine.shared.reload() }
        for model in workspace.editors.values {
            model.editor?.updateTheme()
            model.colorize()
        }
        workspace.window?.contentView?.needsDisplay = true
    }
}

struct ThemePreferences: View {
    @ObservedObject var workspace: Workspace
    @State private var installing = false
    @State private var hoveringCreate = false
    private var theme: Binding<Theme> {
        Binding(get: { workspace.settings.theme ?? Theme() }, set: { workspace.settings.theme = $0 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Picker("Appearance", selection: theme.appearance) {
                ForEach(Appearance.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented)
            HStack(spacing: 12) {
                ForEach(Style.allCases, id: \.self) { style in
                    Button {
                        var next = theme.wrappedValue
                        next.useCustom = false
                        next.style = style
                        theme.wrappedValue = next
                    } label: {
                        preview(style)
                    }.buttonStyle(.plain).accessibilityLabel(style.rawValue)
                }
                Button {
                    theme.wrappedValue.select(theme.wrappedValue.script ?? .whisker)
                } label: { preview(nil) }.buttonStyle(.plain).accessibilityLabel("Custom")
            }
            if theme.wrappedValue.active != nil {
                Divider()
                HStack {
                    Text("Custom theme").fontWeight(.medium)
                    Spacer()
                    Button("Whisker Quest") { theme.wrappedValue.select(.whisker) }
                        .disabled(theme.wrappedValue.script == .whisker)
                    Button("Add from GitHub…") { installing = true }
                        .sheet(isPresented: $installing) {
                            ThemeInstaller { script in
                                let replacing = theme.wrappedValue.active == script
                                theme.wrappedValue.select(script)
                                if replacing { workspace.themeRunner.refresh(workspace, reinstall: true) }
                            }
                        }
                }
                Button {
                    NSWorkspace.shared.open(URL(string: "https://rdeepak2002.github.io/yam-site/#themes")!)
                } label: {
                    Label("Create a theme", systemImage: "arrow.up.right.square")
                        .padding(.vertical, 2).padding(.horizontal, 3)
                }
                .buttonStyle(.bordered)
                .background(Ink.accent.opacity(hoveringCreate ? 0.22 : 0), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(Ink.accent.opacity(hoveringCreate ? 0.95 : 0.35)))
                .onHover { hoveringCreate = $0 }
                .help("Open the theme guide in your browser")
                if let issue = workspace.themeRunner.issue, theme.wrappedValue.script != nil {
                    Text(issue).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                } else if let script = theme.wrappedValue.script {
                    HStack {
                        Label(script.name, systemImage: "sparkles").help(script.publisher?.repository ?? script.path)
                        Spacer()
                        if script.publisher != nil {
                            Toggle("Auto-update on launch", isOn: Binding(get: { theme.wrappedValue.autoUpdate == true },
                                   set: { theme.wrappedValue.autoUpdate = $0 }))
                            Button("Update") { workspace.themeRunner.update() }
                                .disabled(workspace.themeRunner.checking || workspace.themeRunner.status == nil)
                        }
                    }
                    if let status = workspace.themeRunner.status {
                        Text(status).fixedSize(horizontal: false, vertical: true).foregroundStyle(Ink.muted).font(.callout)
                    }
                }
            }
            Text(theme.wrappedValue.active == nil
                 ? "System follows your Mac. Changes apply to YAM, the built-in editor and running terminals. Embedded apps keep their own appearance."
                 : "Whisker Quest keeps its dark palette in every appearance. Other custom themes can choose their own colors.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
        }.padding(6)
    }

    private func preview(_ style: Style?) -> some View {
        let store = ThemeStore.shared
        let custom = theme.wrappedValue.active != nil
        let selected = custom ? style == nil : style == theme.wrappedValue.style
        let palette = style.map { Palette.builtIn($0, dark: store.systemDark) } ?? (custom ? store.palette : .builtIn(.intellij, dark: true))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Ink.accent : Ink.muted)
                Text(style?.rawValue ?? "Custom").fontWeight(.medium)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("  mixer.rs  ").padding(.vertical, 4)
                    .background(Color(hex: palette.base))
                    .overlay(alignment: style == .intellij ? .bottom : .top) { Color(hex: palette.blue).frame(height: 2) }
                VStack(alignment: .leading, spacing: 5) {
                    Text("fn mix() {").foregroundStyle(Color(hex: palette.syntax[2]))
                    Text("  play(\"Orbit\");").foregroundStyle(Color(hex: palette.syntax[1]))
                    Text("}")
                }.frame(maxWidth: .infinity, alignment: .leading).padding(9).background(Color(hex: palette.base))
            }.font(.system(size: 12, design: .monospaced)).foregroundStyle(Color(hex: palette.text))
                .padding(6).background(Color(hex: palette.chrome), in: RoundedRectangle(cornerRadius: 5))
        }.padding(10).contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? Ink.blue : Ink.border, lineWidth: selected ? 2 : 1))
    }
}

private struct ThemeInstaller: View {
    let install: (ThemeScript) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var error: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a custom theme").font(.title2.bold())
            Text("Paste a public GitHub repository link. YAM checks the signed theme.yam on its main branch.")
                .fixedSize(horizontal: false, vertical: true)
            TextField("https://github.com/owner/theme", text: $link)
                .textFieldStyle(.roundedBorder).disabled(task != nil)
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Open Local File…") {
                    do { apply(try ThemeScript.choose()) }
                    catch { self.error = error.localizedDescription }
                }.disabled(task != nil)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Check Theme") {
                    error = nil
                    task = Task {
                        defer { task = nil }
                        do {
                            guard let package = try await ThemePublisher.download(link) else { return }
                            try Task.checkCancellation()
                            apply(try ThemeScript.install(package))
                        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                    }
                }.keyboardShortcut(.defaultAction).disabled(link.isEmpty || task != nil)
            }
        }.frame(width: 438).padding(24).onDisappear { task?.cancel() }
    }

    private func apply(_ script: ThemeScript?) {
        if let script { install(script); dismiss() }
    }
}
