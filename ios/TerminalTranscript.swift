import Foundation

// Reuse ICU patterns across terminal updates and window resizes.
// The trailing-space match must start at the beginning of a run.
// Otherwise a long indented line causes a retry for every space.
enum TranscriptPatterns {
    static let controls = try! NSRegularExpression(pattern: "\u{1b}\\[([0-9;:]*)[ -/]*([@-~])")
    static let trims = try! NSRegularExpression(pattern: #"(?m)^[ \t]*([─━═])\1{7,}[ \t]*$|(?<![ \t])[ \t]+$"#)
    static let recaps = try! NSRegularExpression(pattern: #"(?im)^※ +recap: .+(?:\n  [\p{L}\p{N}/].*)+"#)
    static let indent = try! NSRegularExpression(pattern: #"\n  "#)
    static let wraps = try! NSRegularExpression(pattern: #"(?m)^ {0,2}[^ \n][^\n]{53,}[\p{L}\p{N},](\n {2})(?=[\p{Ll}])"#)
    static let blanks = try! NSRegularExpression(pattern: "\\n{3,}|\\n+\\z")
}

// Agents often send hardcoded colors for the host's appearance. Only adjust
// plain foreground runs on the phone's own background. Preserve colored cells,
// inverse video, selections and diff highlights exactly as supplied.
enum TranscriptContrast {
    private static let linear = (0...255).map { byte -> Double in
        let value = Double(byte) / 255
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    private static func luminance(_ rgb: Int) -> Double {
        linear[(rgb >> 16) & 255] * 0.2126 + linear[(rgb >> 8) & 255] * 0.7152 + linear[rgb & 255] * 0.0722
    }

    static func ratio(_ a: Int, _ b: Int) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    private static func blend(_ from: Int, _ to: Int, percent: Int) -> Int {
        func channel(_ shift: Int) -> Int {
            let a = (from >> shift) & 255, b = (to >> shift) & 255
            return ((a * (100 - percent) + b * percent + 50) / 100) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }

    static func readable(_ rgb: Int, on background: Int, toward text: Int, dim: Bool) -> Int {
        let start = dim ? blend(rgb, background, percent: 35) : rgb
        if ratio(start, background) >= 4.5 { return start }
        for percent in stride(from: 10, to: 100, by: 10) {
            let candidate = blend(start, text, percent: percent)
            if ratio(candidate, background) >= 4.5 { return candidate }
        }
        return text
    }
}

#if canImport(UIKit)
import SwiftUI
import UIKit

// tmux provides logical lines and SGR, not a stream of trusted commands.
// Render text locally and leave cursor positioning to the Mac's terminal.
private struct TerminalStyle {
    var fg: Int?, bg: Int?
    var bold = false, dim = false, inverse = false, underline = false, italic = false, strike = false

    mutating func apply(_ codes: [Int], palette: Palette) {
        var i = 0
        while i < codes.count {
            let code = codes[i]
            i += 1
            switch code {
            case 0: self = TerminalStyle()
            case 1: bold = true
            case 2: dim = true
            case 3: italic = true
            case 4: underline = true
            case 7: inverse = true
            case 9: strike = true
            case 22: bold = false; dim = false
            case 23: italic = false
            case 24: underline = false
            case 27: inverse = false
            case 29: strike = false
            case 30...37: fg = palette.ansi[code - 30]
            case 39: fg = nil
            case 40...47: bg = palette.ansi[code - 40]
            case 49: bg = nil
            case 90...97: fg = palette.ansi[code - 90 + 8]
            case 100...107: bg = palette.ansi[code - 100 + 8]
            case 38, 48:
                guard i < codes.count else { return }
                let rgb: Int
                if codes[i] == 5, i + 1 < codes.count, (0...255).contains(codes[i + 1]) {
                    let n = codes[i + 1]
                    i += 2
                    if n < 16 { rgb = palette.ansi[n] }
                    else if n >= 232 { rgb = (8 + (n - 232) * 10) * 0x010101 }
                    else {
                        let v = n - 16, ramp = [0, 95, 135, 175, 215, 255]
                        rgb = ramp[v / 36] << 16 | ramp[(v / 6) % 6] << 8 | ramp[v % 6]
                    }
                } else if codes[i] == 2, i + 3 < codes.count, codes[(i+1)...(i+3)].allSatisfy({ (0...255).contains($0) }) {
                    rgb = codes[i+1] << 16 | codes[i+2] << 8 | codes[i+3]
                    i += 4
                } else { return }
                if code == 38 { fg = rgb } else { bg = rgb }
            default: break
            }
        }
    }

    @MainActor func attributes(_ palette: Palette, size: CGFloat, agent: Bool) -> [NSAttributedString.Key: Any] {
        func color(_ rgb: Int) -> UIColor { UIColor(Color(hex: rgb)) }
        var font = UIFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
        if italic, let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            font = UIFont(descriptor: descriptor, size: size)
        }
        var attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color(inverse ? bg ?? palette.base : fg ?? palette.text).withAlphaComponent(dim ? 0.65 : 1)
        ]
        if inverse || bg != nil {
            attrs[.backgroundColor] = color(inverse ? fg ?? palette.text : bg ?? palette.base)
        } else if agent, let fg {
            attrs[.foregroundColor] = color(TranscriptContrast.readable(fg, on: palette.base, toward: palette.text, dim: dim))
        }
        if underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return attrs
    }
}

struct TerminalTranscript: UIViewRepresentable {
    let text: String
    let palette: Palette
    let agent: String?
    let size: CGSize

    final class Coordinator {
        var last: String?
        var palette: Palette?
        var width: Int?
        var height: CGFloat?
        var revision = 0
        var fontSize: CGFloat?
        var agent: String?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.alwaysBounceVertical = true
        view.backgroundColor = .clear
        view.keyboardDismissMode = .interactive
        view.textContainerInset = UIEdgeInsets(top: 12, left: 11, bottom: 14, right: 11)
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityIdentifier = "terminal.transcript"
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let cache = context.coordinator
        guard self.size.width > 26 && self.size.height > 0 else { return }
        let size = UIFontMetrics(forTextStyle: .footnote).scaledValue(for: self.size.width > 570 ? 15 : 13, compatibleWith: view.traitCollection)
        let width = Int(self.size.width)
        let redraw = cache.last != text || cache.palette != palette || cache.width != width ||
            cache.fontSize != size || cache.agent != agent
        guard redraw || cache.height != self.size.height else { return }
        let bottom = max(0, view.contentSize.height - (cache.height ?? view.bounds.height))
        let offset = view.contentOffset
        let follow = (cache.last?.isEmpty != false || offset.y >= bottom - 24) &&
            !view.isDragging && !view.isDecelerating && view.selectedRange.length == 0
        let selection = view.selectedRange
        cache.last = text
        cache.height = self.size.height
        cache.width = width
        cache.palette = palette
        cache.fontSize = size
        cache.agent = agent
        if redraw {
            view.attributedText = render(size: size, width: max(1, self.size.width - 22))
            if selection.length > 0, NSMaxRange(selection) <= view.textStorage.length { view.selectedRange = selection }
            view.textContainer.size = CGSize(width: self.size.width - 22, height: .greatestFiniteMagnitude)
        }
        view.layoutManager.ensureLayout(for: view.textContainer)
        view.layoutIfNeeded()
        let end = max(0, view.contentSize.height - self.size.height)
        view.setContentOffset(CGPoint(x: 0, y: follow ? end : min(offset.y, end)), animated: false)
        // SwiftUI can assign the final bounds after updateUIView returns.
        // Recheck the bottom once after TextKit has laid out the actual width.
        cache.revision += 1
        let revision = cache.revision
        guard follow else { return }
        DispatchQueue.main.async { [weak view, weak cache] in
            guard let view, cache?.revision == revision, view.bounds.height > 0,
                  !view.isDragging, !view.isTracking, !view.isDecelerating,
                  view.selectedRange.length == 0 else { return }
            view.layoutManager.ensureLayout(for: view.textContainer)
            view.layoutIfNeeded()
            let end = max(0, view.contentSize.height - view.bounds.height)
            view.setContentOffset(CGPoint(x: 0, y: end), animated: false)
        }
    }

    @MainActor func render(size: CGFloat, width: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        // Earlier Macs send the unmodified desktop layout. New hosts already
        // stacked the welcome columns, so the same conversion is a no-op.
        let claude = agent == "Claude Code"
        let snapshot = text.isEmpty ? "Waiting for terminal…" : text.replacingOccurrences(of: "\r\n", with: "\n")
        let content = MobileTerminalText.prepare(snapshot, agent: agent) as NSString
        var style = TerminalStyle(), pos = 0
        func append(_ end: Int) {
            guard end > pos else { return }
            let part = content.substring(with: NSRange(location: pos, length: end - pos))
            var attributes = style.attributes(palette, size: size, agent: agent != nil)
            // Claude can send the Mac’s neutral prompt stripe as truecolor.
            // Adapt it to the phone while retaining colored diff highlights.
            if claude, palette.isPromptFill(style.inverse ? style.fg ?? palette.text : style.bg) {
                attributes[.backgroundColor] = UIColor(Color(hex: palette.hover))
                attributes[.foregroundColor] = UIColor(Color(hex: palette.text))
            }
            result.append(NSAttributedString(string: part, attributes: attributes))
        }
        for match in TranscriptPatterns.controls.matches(in: content as String, range: NSRange(location: 0, length: content.length)) {
            append(match.range.location)
            if content.substring(with: match.range(at: 2)) == "m" {
                let codes = content.substring(with: match.range(at: 1)).components(separatedBy: ";").map { Int($0) ?? 0 }
                style.apply(codes, palette: palette)
            }
            pos = NSMaxRange(match.range)
        }
        append(content.length)
        // Measure standalone dividers after stripping ANSI. Their Mac-side
        // indentation and padding don't belong in the phone's column budget.
        // Keep borders inside tables and lines in diffs intact.
        for match in TranscriptPatterns.trims.matches(in: result.string, range: NSRange(location: 0, length: result.length)).reversed() {
            let first = match.range(at: 1)
            guard first.location != NSNotFound else {
                result.deleteCharacters(in: match.range)
                continue
            }
            let glyph = result.attributedSubstring(from: first)
            let columns = max(1, Int((width - 2) / max(1, glyph.size().width)) - 1)
            let length = result.mutableString.substring(with: match.range).trimmingCharacters(in: .whitespaces).utf16.count
            var attrs = glyph.attributes(at: 0, effectiveRange: nil)
            if claude { attrs[.foregroundColor] = UIColor(Color(hex: palette.text)).withAlphaComponent(0.38) }
            let rule = String(repeating: glyph.string, count: min(columns, length))
            result.replaceCharacters(in: match.range, with: NSAttributedString(string: rule, attributes: attrs))
        }
        if claude {
            // Reflow long, indented prose that Claude already wrapped to
            // the host width. Keep blank lines, lists and code boundaries.
            // A recap is one paragraph, even when the next host row starts
            // with a capital, a keyboard shortcut or a slash command.
            for block in TranscriptPatterns.recaps.matches(in: result.string, range: NSRange(location: 0, length: result.length)).reversed() {
                for join in TranscriptPatterns.indent.matches(in: result.string, range: block.range).reversed() {
                    result.replaceCharacters(in: join.range, with: " ")
                }
            }
            for match in TranscriptPatterns.wraps.matches(in: result.string, range: NSRange(location: 0, length: result.length)).reversed() {
                result.replaceCharacters(in: match.range(at: 1), with: " ")
            }
        }
        for match in TranscriptPatterns.blanks.matches(in: result.string, range: NSRange(location: 0, length: result.length)).reversed() {
            result.replaceCharacters(in: match.range, with: NSMaxRange(match.range) == result.length ? "" : "\n\n")
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byWordWrapping
        result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        return result
    }
}
#endif
