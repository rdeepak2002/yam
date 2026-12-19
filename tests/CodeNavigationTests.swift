import Foundation

@main
enum CodeNavigationTests {
    static func main() {
        func labels(at cursor: Int?) -> [Int] {
            (1...5).map { SourceLines.displayNumber($0, relativeTo: cursor) }
        }
        precondition(labels(at: nil) == [1, 2, 3, 4, 5])
        precondition(labels(at: 1) == [1, 1, 2, 3, 4])
        precondition(labels(at: 3) == [2, 1, 3, 1, 2])
        precondition(labels(at: 5) == [4, 3, 2, 1, 5])
        var lines = SourceLines()
        let source = NSMutableString(string: "a🎧\r\nmix\n")
        precondition(lines.location(at: 8, in: source) == SourceLocation(line: 2, column: 3))
        precondition(lines.location(at: 3, in: source) == SourceLocation(line: 1, column: 3))
        precondition(lines.location(at: 9, in: source) == SourceLocation(line: 3, column: 0))
        precondition(lines.span(of: 3, in: source) == NSRange(location: 9, length: 0))
        precondition(lines.span(of: 4, in: source) == nil)
        precondition(lines.offset(of: SourceLocation(line: 1, column: 2), in: source) == 1)
        precondition(lines.offset(of: SourceLocation(line: 1, column: .max), in: source) == 3)
        precondition(lines.offset(of: SourceLocation(line: .max, column: 0), in: source) == 9)
        source.insert("fx\n", at: 5)
        lines.invalidate(from: 5)
        precondition(lines.location(at: 8, in: source) == SourceLocation(line: 3, column: 0))
        source.deleteCharacters(in: NSRange(location: 3, length: 2))
        lines.invalidate(from: 3)
        precondition(lines.location(at: 6, in: source) == SourceLocation(line: 2, column: 0))
        source.setString("")
        lines.invalidate(from: 0)
        precondition(lines.location(at: 0, in: source) == SourceLocation(line: 1, column: 0))

        var history = CodeHistory()
        func entry(_ id: String, line: Int = 1) -> CodeHistory.Entry {
            .init(pane: id, location: .init(line: line, column: 4))
        }
        let open: Set<String> = ["local", "ssh"]
        let a = entry("local"), b = entry("ssh"), c = entry("ssh", line: 15)
        history.record(a)
        history.record(a)
        history.record(entry("closed"))
        history.record(b)
        precondition(history.move(.back, from: c, open: open) == b)
        precondition(history.move(.back, from: b, open: open) == a)
        precondition(history.move(.back, from: a, open: open) == nil)
        precondition(history.move(.forward, from: a, open: open) == b)
        history.record(b)
        precondition(history.move(.forward, from: a, open: open) == nil)
        history.record(a)
        history.record(b)
        history.record(c)
        precondition(history.move(.back, from: a, open: open) == c)
        history.forgetDocument(in: "local")
        precondition(history.move(.forward, from: c, open: open) == nil)
        precondition(history.move(.back, from: c, open: open) == b)
        precondition(history.move(.back, from: b, open: open) == nil)
        for line in 1...150 { history.record(entry("ssh", line: line)) }
        for line in (51...150).reversed() {
            precondition(history.move(.back, from: a, open: open) == entry("ssh", line: line))
        }
        precondition(history.move(.back, from: a, open: open) == nil)
        print("UTF-16 navigation, line edits, history branches and closed panels passed")
    }
}
