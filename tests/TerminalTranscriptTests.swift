import Foundation

@main
struct TranscriptTests {
    static func main() {
        func rules(_ string: String) -> [String] {
            let text = string as NSString
            return TranscriptPatterns.trims.matches(in: string, range: NSRange(location: 0, length: text.length))
                .compactMap { match in
                    let range = match.range(at: 1)
                    return range.location == NSNotFound ? nil : text.substring(with: range)
                }
        }
        for character in ["─", "━", "═"] {
            let rule = String(repeating: character, count: 162)
            precondition(rules("📦\n  \(rule)  \n❯\n\(rule)\t\n") == [character, character])
            precondition(rules("├\(rule)┤\n+ \(rule)\n\(rule) text").isEmpty)
        }
        let indented = String(repeating: " ", count: 32760) + "line   "
        let range = NSRange(location: 0, length: indented.utf16.count)
        let trimmed = TranscriptPatterns.trims.stringByReplacingMatches(in: indented, range: range, withTemplate: "")
        precondition(trimmed == String(indented.dropLast(3)))
        let recap = "※ recap: Build the rocket\n  Cmd+S to save.\n  /config\n\n    let x = 2"
        let matches = TranscriptPatterns.recaps.matches(in: recap, range: NSRange(location: 0, length: recap.utf16.count))
        precondition(matches.count == 1)
        precondition((recap as NSString).substring(with: matches[0].range).hasSuffix("/config"))
        precondition(TranscriptContrast.ratio(0, 0xFFFFFF) == 21)
        precondition(TranscriptContrast.ratio(0x777777, 0xFFFFFF) < 4.5)
        for (background, text) in [(0xFFFFFF, 0x1E1F22), (0x1E1F22, 0xDFE1E5), (0x1E1E1E, 0xCCCCCC)] {
            for rgb in [0x666666, 0xFFEA49, 0x966C1E, 0xFF0000, 0x808080, 0xFFFFFF, 0, text] {
                for dim in [true, false] {
                    let adjusted = TranscriptContrast.readable(rgb, on: background, toward: text, dim: dim)
                    precondition(TranscriptContrast.ratio(adjusted, background) >= 4.5)
                    if !dim && TranscriptContrast.ratio(rgb, background) >= 4.5 {
                        precondition(rgb == adjusted)
                    }
                }
            }
        }
        print("Agent hint contrast on light and dark backgrounds passed")
        print("Long whitespace, standalone dividers, Unicode, recap and table boundaries passed")
    }
}
