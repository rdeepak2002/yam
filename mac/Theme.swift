import SwiftUI

enum Style: String, CaseIterable, Codable {
    case intellij = "IntelliJ"
    case vscode = "VS Code"
}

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
}

/// Each palette supplies UI roles, six syntax classes and ANSI colors 0–15.
/// Truecolor sequences and third-party application windows own their colors.
struct Palette: Equatable {
    var base, chrome, border, hover, selected, blue, accent, text, muted, green, amber: Int
    var syntax: [Int]
    var ansi: [Int]

    static func builtIn(_ style: Style, dark: Bool) -> Palette {
        switch (style, dark) {
        case (.intellij, true):
            Palette(base: 0x1E1F22, chrome: 0x2B2D30, border: 0x393B40, hover: 0x393B40,
                    selected: 0x2E436E, blue: 0x548AF7, accent: 0x83ADFA, text: 0xDFE1E5,
                    muted: 0x9DA0A8, green: 0x6BC18B, amber: 0xE8A35A,
                    syntax: [0x90949D, 0x6AAB73, 0xCF8E6D, 0x2AACB8, 0xC0A5DC, 0x56A8F5],
                    ansi: [0x17181A, 0xF27670, 0x73C991, 0xE8B36A, 0x6D9EF8, 0xB790E4, 0x65BBC0, 0xDFE1E5,
                           0x8A8E96, 0xFF9189, 0x93DFA8, 0xFFD68A, 0x90B8FF, 0xD8ADFF, 0x86DCE1, 0xFFFFFF])
        case (.intellij, false):
            Palette(base: 0xFFFFFF, chrome: 0xF7F8FA, border: 0xDFE1E5, hover: 0xE9EBF0,
                    selected: 0xD4E2FF, blue: 0x3574F0, accent: 0x245FCE, text: 0x1E1F22,
                    muted: 0x626570, green: 0x18763C, amber: 0x99560B,
                    syntax: [0x70757F, 0x067D17, 0x0033B3, 0x1750EB, 0x871094, 0x00627A],
                    ansi: [0x1E1F22, 0xC32335, 0x147936, 0x945D08, 0x255BC1, 0x8839A8, 0x006E83, 0xB8BBC2,
                           0x686D77, 0xD82E39, 0x0B873D, 0xAD6000, 0x3467DF, 0xA02FB7, 0x007D89, 0xFFFFFF])
        case (.vscode, true):
            Palette(base: 0x1F1F1F, chrome: 0x181818, border: 0x333333, hover: 0x2A2D2E,
                    selected: 0x04395E, blue: 0x0078D4, accent: 0x4FC1FF, text: 0xD4D4D4,
                    muted: 0xA5A5A5, green: 0x89D185, amber: 0xD7BA7D,
                    syntax: [0x6A9955, 0xCE9178, 0x569CD6, 0xB5CEA8, 0x4EC9B0, 0xDCDCAA],
                    ansi: [0x000000, 0xCD3131, 0x0DBC79, 0xE5E510, 0x2472C8, 0xBC3FBC, 0x11A8CD, 0xE5E5E5,
                           0x666666, 0xF14C4C, 0x23D18B, 0xF5F543, 0x3B8EEA, 0xD670D6, 0x29B8DB, 0xFFFFFF])
        case (.vscode, false):
            Palette(base: 0xFFFFFF, chrome: 0xF8F8F8, border: 0xE5E5E5, hover: 0xE8E8E8,
                    selected: 0xC8E2F8, blue: 0x0078D4, accent: 0x005FB8, text: 0x242424,
                    muted: 0x616161, green: 0x107C10, amber: 0x895503,
                    syntax: [0x008000, 0xA31515, 0x0000FF, 0x098658, 0x267F99, 0x795E26],
                    ansi: [0x000000, 0xCD3131, 0x107C10, 0x986801, 0x0451A5, 0xAF00DB, 0x007680, 0xBCBCBC,
                           0x666666, 0xD12323, 0x0B820B, 0x986801, 0x0451A5, 0xAF00DB, 0x007680, 0xFFFFFF])
        }
    }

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
    private(set) var palette = Palette.builtIn(.intellij, dark: true)

    func apply(_ theme: Theme, to workspace: Workspace) {
        let night = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let base = Palette.builtIn(theme.style, dark: night)
        let next = workspace.themeRunner.scene?.data.applying(to: base) ?? base
        guard next != palette || style != theme.style || dark != night else { return }
        style = theme.style
        dark = night
        palette = next
        workspace.window?.backgroundColor = NSColor(Ink.chrome)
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
                        theme.wrappedValue = Theme(style: style, appearance: theme.wrappedValue.appearance)
                    } label: {
                        preview(style)
                    }.buttonStyle(.plain).accessibilityLabel(style.rawValue)
                }
            }
            Divider()
            HStack {
                Text("Custom theme").fontWeight(.medium)
                Spacer()
                Button("Off") { theme.wrappedValue.script = nil }
                    .disabled(theme.wrappedValue.script == nil)
                Button("Whisker Quest") { theme.wrappedValue.script = .whisker }
                    .disabled(theme.wrappedValue.script == .whisker)
                Button("Choose Theme…") {
                    do { if let script = try ThemeScript.choose() { theme.wrappedValue.script = script } }
                    catch { workspace.error = error.localizedDescription }
                }
            }
            Link(destination: URL(string: "https://github.com/rdeepak2002/yam/blob/main/docs/themes.md")!) {
                Label("Create a theme", systemImage: "arrow.up.right.square")
            }.help("Read the theme guide and example on GitHub")
            if let issue = workspace.themeRunner.issue, theme.wrappedValue.script != nil {
                Text(issue).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
            } else if let script = theme.wrappedValue.script {
                HStack {
                    Label(script.name, systemImage: "sparkles").help(script.publisher?.repository ?? script.path)
                    if let status = workspace.themeRunner.status { Text(status).foregroundStyle(Ink.muted) }
                }
            }
            Text("System follows your Mac. Changes apply to YAM, the built-in editor and running terminals. Embedded apps keep their own appearance.")
                .foregroundStyle(Ink.muted).font(.callout).fixedSize(horizontal: false, vertical: true)
        }.padding(6)
    }

    private func preview(_ style: Style) -> some View {
        let palette = Palette.builtIn(style, dark: ThemeStore.shared.dark)
        let selected = style == theme.wrappedValue.style
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Ink.accent : Ink.muted)
                Text(style.rawValue).fontWeight(.medium)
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
