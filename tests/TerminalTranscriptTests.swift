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
        print("Long whitespace, standalone dividers, Unicode, recap and table boundaries passed")
    }
}
