import Foundation

struct SourceLocation: Equatable, Sendable {
    let line, column: Int
}

/// One-based lines, zero-based UTF-16 columns. The gutter, caret readout,
/// diagnostics and language queries all refer to the same text storage.
struct SourceLines {
    /// Both arguments are one-based. A nil cursor selects absolute numbering.
    static func displayNumber(_ line: Int, relativeTo cursor: Int?) -> Int {
        guard let cursor, cursor != line else { return line }
        return abs(line - cursor)
    }

    private var starts = [0]
    private var complete = false

    // First line start strictly after the requested character.
    private func upperBound(_ offset: Int) -> Int {
        var lo = 0, hi = starts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if starts[mid] <= offset { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    mutating func invalidate(from offset: Int) {
        // An edit at the beginning of a line may change a CRLF pair.
        let keep = upperBound(max(0, offset - 1))
        if keep < starts.count { starts.removeSubrange(keep...) }
        complete = false
    }

    private mutating func scan(_ source: NSString, to offset: Int = .max, line: Int = .max) {
        guard !complete else { return }
        while let start = starts.last, start < offset, starts.count < line {
            guard start < source.length else { complete = true; return }
            var end = 0, contents = 0
            source.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: start, length: 0))
            guard end > contents else { complete = true; return }
            starts.append(end)
        }
    }

    mutating func location(at offset: Int, in source: NSString) -> SourceLocation {
        let index = min(source.length, max(0, offset))
        scan(source, to: index)
        let line = upperBound(index)
        return SourceLocation(line: line, column: index - starts[line - 1])
    }

    mutating func span(of line: Int, in source: NSString) -> NSRange? {
        guard line > 0 else { return nil }
        scan(source, line: line)
        guard line <= starts.count else { return nil }
        let start = starts[line - 1]
        var end = 0
        source.getLineStart(nil, end: nil, contentsEnd: &end, for: NSRange(location: start, length: 0))
        return NSRange(location: start, length: end - start)
    }

    mutating func offset(of point: SourceLocation, in source: NSString) -> Int {
        guard let range = span(of: max(1, point.line), in: source) else { return source.length }
        let offset = range.location + min(range.length, max(0, point.column))
        guard offset < NSMaxRange(range) else { return offset }
        return source.rangeOfComposedCharacterSequence(at: offset).location
    }
}

/// A space has its own history. Store panel IDs so identical paths on
/// different machines and independent splits cannot be confused.
struct CodeHistory {
    struct Entry: Equatable {
        let pane: String
        let location: SourceLocation
    }
    enum Direction { case back, forward }
    private var back = [Entry]()
    private var forward = [Entry]()

    mutating func forgetDocument(in pane: String) {
        back.removeAll { $0.pane == pane }
        forward.removeAll { $0.pane == pane }
    }

    mutating func record(_ entry: Entry) {
        forward.removeAll()
        if back.last != entry { back.append(entry) }
        if back.count > 100 { back.removeFirst() }
    }

    mutating func move(_ direction: Direction, from current: Entry, open: Set<String>) -> Entry? {
        while let entry = direction == .back ? back.popLast() : forward.popLast() {
            guard open.contains(entry.pane), entry != current else { continue }
            if direction == .back { forward.append(current) } else { back.append(current) }
            return entry
        }
        return nil
    }
}
