import SwiftUI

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
