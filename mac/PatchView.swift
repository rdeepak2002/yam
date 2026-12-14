import SwiftUI

/// Keep both columns inside a single vertical scroll view. A long line
/// wraps within its side and the opposite row grows to match it.
struct PatchView: View {
    let patch: Patch
    let path: String
    let split: Bool
    @Binding var extended: Bool
    @Environment(\.colorScheme) private var scheme

    private func tone(_ light: Int, _ dark: Int) -> Color {
        Color(hex: scheme == .dark ? dark : light)
    }
    private var secondary: Color { tone(0x59636E, 0x9198A1) }
    private var foreground: Color { tone(0x1F2328, 0xF0F6FC) }
    private var gutter: CGFloat {
        let digits = String(patch.largestLine).count
        return CGFloat(max(4, digits)) * 7.5 + 12
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(split ? patch.split : patch.unified) { row in
                    let first = row.left.map { patch.lines[$0] }
                    if let first, first.kind == .hunk || first.kind == .header {
                        metadata(first)
                    } else if split {
                        HStack(spacing: 0) {
                            cell(first, right: false)
                            Divider()
                            cell(row.right.map { patch.lines[$0] }, right: true)
                        }.fixedSize(horizontal: false, vertical: true)
                    } else {
                        cell(first, right: false)
                    }
                }
            }.padding(.vertical, 8)
        }.font(.system(size: 12, design: .monospaced))
            .background(tone(0xFFFFFF, 0x0D1117))
    }

    private func metadata(_ line: PatchLine) -> some View {
        let hunk = line.kind == .hunk
        return HStack(spacing: 12) {
            if hunk {
                Button { extended.toggle() } label: {
                    Image(systemName: extended ? "arrow.down.and.line.horizontal.and.arrow.up" : "arrow.up.and.line.horizontal.and.arrow.down")
                        .frame(width: split ? gutter : gutter * 2, height: 30)
                        .background(tone(0xB6E3FF, 0x19365B))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(tone(0x0969DA, 0x79C0FF))
                    .help(extended ? "Show 3 lines of context" : "Show 30 lines of context")
                    .accessibilityLabel(extended ? "Reduce context" : "Expand context")
            }
            Text(line.text).textSelection(.enabled).foregroundStyle(secondary)
                .padding(.leading, hunk ? 0 : 12)
            Spacer(minLength: 4)
        }.frame(minHeight: hunk ? 30 : 22)
            .background(hunk ? tone(0xDDF4FF, 0x121D2F) : .clear)
            .padding(.top, hunk && line.id > (patch.unified.first?.id ?? 0) ? 6 : 0)
    }

    private func cell(_ line: PatchLine?, right: Bool) -> some View {
        let kind = line?.kind
        let plus = kind == .added, minus = kind == .removed
        let fill = plus ? tone(0xDAFBE1, 0x122D20) : minus ? tone(0xFFEBE9, 0x351B1F) : Color.clear
        let tint = plus ? tone(0xACEEBB, 0x174529) : minus ? tone(0xFFCECB, 0x582226) : Color.clear
        return HStack(alignment: .top, spacing: 0) {
            if !split || !right { number(line?.old, color: tint) }
            if !split || right { number(line?.new, color: tint) }
            Text(plus ? "+" : minus ? "-" : " ").frame(width: 24).foregroundStyle(foreground)
            if let line {
                Text(code(line)).foregroundStyle(foreground).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.trailing, 8)
            }
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, minHeight: 20, maxHeight: .infinity, alignment: .topLeading)
            .background(line == nil ? tone(0xF6F8FA, 0x151B23) : fill)
    }

    private func number(_ value: Int?, color: Color) -> some View {
        Text(value.map(String.init) ?? " ")
            .foregroundStyle(secondary).padding(.trailing, 8)
            .frame(width: gutter, alignment: .trailing)
            .frame(minHeight: 20, maxHeight: .infinity, alignment: .topTrailing)
            .background(color)
    }

    private func code(_ line: PatchLine) -> AttributedString {
        let text = NSMutableAttributedString(string: line.text)
        let colors = [tone(0x59636E, 0x8B949E), tone(0x0A3069, 0xA5D6FF),
                      tone(0xCF222E, 0xFF7B72), tone(0x0550AE, 0x79C0FF),
                      tone(0x953800, 0xFFA657), tone(0x6639BA, 0xD2A8FF)]
        if text.length < 4096 {
            for token in SourceSyntax.analyze(line.text, path: path).tokens {
                text.addAttribute(.foregroundColor, value: NSColor(colors[token.group - 1]), range: token.range)
            }
        }
        if let emphasis = line.emphasis {
            let color = line.kind == .added ? tone(0xACEEBB, 0x196C2E) : tone(0xFFCECB, 0x9F242A)
            text.addAttribute(.backgroundColor, value: NSColor(color), range: emphasis)
        }
        if text.length > 0 { text.deleteCharacters(in: NSRange(location: 0, length: 1)) }
        return AttributedString(text)
    }
}
