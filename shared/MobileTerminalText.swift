import Foundation

/// Make desktop TUI chrome readable in the phone's wrapping text view.
/// Operates only on the shared terminal snapshot. Never looks up a conversation
/// by directory, reads private agent logs, or resizes the underlying PTY.
enum MobileTerminalText {
    private static let sgr = try! NSRegularExpression(pattern: "\u{1b}\\[[0-9;:]*m")
    private static let piUsage = try! NSRegularExpression(pattern: #"^[0-9]+(?:\.[0-9]+)?%/[0-9]"#)
    private static let reset = "\u{1b}[0m"

    private static func plain(_ row: String) -> String {
        sgr.stringByReplacingMatches(in: row, range: NSRange(row.startIndex..., in: row), withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func heading(_ title: String) -> String {
        reset + "\u{1b}[1m" + title + reset
    }

    /// Read the columns top to bottom. A row-by-row soft wrap mixes unrelated
    /// headings, tips, account information and artwork on narrow screens.
    private static func welcome(_ rows: ArraySlice<String>, claude: Bool) -> String? {
        guard let first = rows.first, let last = rows.last else { return nil }
        let title = plain(first).trimmingCharacters(in: CharacterSet(charactersIn: "╭─╮ "))
        let bottom = plain(last)
        guard bottom.hasPrefix("╰──"), bottom.hasSuffix("──╯"),
              bottom.dropFirst().dropLast().allSatisfy({ $0 == "─" }) else { return nil }
        if claude {
            guard title.hasPrefix("Claude Code v") else { return nil }
        } else if !title.isEmpty { return nil }

        var main = [String](), side = [String]()
        for line in rows.dropFirst().dropLast() {
            let row = plain(line)
            guard row.hasPrefix("│"), row.hasSuffix("│") else { return nil }
            let fields = row.dropFirst().dropLast().split(separator: "│", omittingEmptySubsequences: false)
            guard fields.count == (claude ? 2 : 1) else { return nil }
            let left = fields[0].trimmingCharacters(in: .whitespaces)
            let art = left.unicodeScalars.filter { $0 != "*" && $0 != " " }
            let mascot = claude && !art.isEmpty && art.allSatisfy { (0x2580...0x259f).contains($0.value) }
            if !left.isEmpty && !mascot { main.append(left) }
            if claude {
                let item = fields[1].trimmingCharacters(in: .whitespaces)
                if item.isEmpty || item.allSatisfy({ $0 == "─" }) { continue }
                if item == "Tips for getting started" || item == "Recent activity" {
                    side.append("\n" + heading(item))
                } else {
                    side.append(item)
                }
            }
        }
        if claude {
            guard !main.isEmpty, !side.isEmpty else { return nil }
            main.insert(heading(title), at: 0)
        } else {
            guard let first = main.first, first.hasPrefix(">_ OpenAI Codex") else { return nil }
            main[0] = heading(first)
        }
        return (main + side).joined(separator: "\n")
    }

    /// Recent Codex builds center a large braille logo below the version and
    /// project path. Only remove the contiguous logo in this startup layout.
    private static func logoEnd(_ rows: [String], after title: Int) -> Int? {
        guard title + 2 < rows.count, plain(rows[title]).hasPrefix(">_ OpenAI Codex (v") else { return nil }
        let path = plain(rows[title + 1])
        guard path.hasPrefix("~") || path.hasPrefix("/") else { return nil }
        var end = title + 2
        while end < rows.count && plain(rows[end]).isEmpty { end += 1 }
        let start = end
        while end < rows.count && end - start < 32 {
            let line = plain(rows[end])
            guard !line.isEmpty, line.unicodeScalars.allSatisfy({
                $0 == " " || (0x2800...0x28ff).contains($0.value)
            }) else { break }
            end += 1
        }
        guard end - start >= 6, end < rows.count, plain(rows[end]).isEmpty else { return nil }
        return end
    }

    static func prepare(_ text: String, agent: String?) -> String {
        guard let agent, ["Claude Code", "Codex", "Pi"].contains(agent) else { return text }
        var rows = text.components(separatedBy: "\n")
        var i = 0
        while i < rows.count {
            if agent != "Pi", rows[i].contains("╭"), plain(rows[i]).hasPrefix("╭──"),
               plain(rows[i]).hasSuffix("──╮"),
               let end = rows[(i + 1)..<min(rows.count, i + 26)].firstIndex(where: { $0.contains("╰") }),
               let card = welcome(rows[i...end], claude: agent == "Claude Code") {
                rows.replaceSubrange(i...end, with: [card])
            } else if agent == "Codex", rows[i].contains("OpenAI Codex"), let end = logoEnd(rows, after: i) {
                rows.replaceSubrange((i + 2)..<end, with: [reset])
            }
            i += 1
        }

        // Drop the gap before the right-aligned status without removing a
        // warning, changing a diff, or collapsing indentation inside code.
        if let last = rows.lastIndex(where: { !plain($0).isEmpty }), rows[last].contains("        ") {
            let status = plain(rows[last])
            let shortcuts = status.hasPrefix("? for shortcuts") || status.hasPrefix("← for agents · ? for shortcuts")
            let usage = agent == "Pi" && piUsage.firstMatch(in: status, range: NSRange(status.startIndex..., in: status)) != nil
            if shortcuts || usage {
                rows[last] = rows[last].replacingOccurrences(of: " {8,}", with: "  ", options: .regularExpression)
            }
        }
        return rows.joined(separator: "\n")
    }
}
