import Foundation

struct PatchLine: Identifiable {
    enum Kind { case added, removed, context, header, hunk }
    let id: Int
    let kind: Kind
    let old, new: Int?
    let text: String
    var emphasis: NSRange?
}

struct Patch {
    // Index the same parsed lines for both presentations. Nil means a
    // blank cell opposite an insertion or deletion in a split diff.
    struct Row: Identifiable {
        let id: Int
        let left, right: Int?
    }

    let hash, raw: String
    private(set) var unified = [Row]()
    private(set) var split = [Row]()
    private(set) var lines = [PatchLine]()
    private(set) var largestLine = 0
    private(set) var additions = 0
    private(set) var deletions = 0

    init(_ raw: String, hash: String) {
        self.hash = hash
        self.raw = raw
        var old = 0, new = 0
        var hunk = false
        let input = (raw as NSString).components(separatedBy: "\n")
        for (index, row) in input.enumerated() {
            if index == input.count - 1 && row.isEmpty { break }
            let text = row.hasSuffix("\r") ? String(row.dropLast()) : row
            var before: Int?, after: Int?
            let kind: PatchLine.Kind
            if text.hasPrefix("@@ ") {
                let parts = text.split(separator: " ")
                guard parts.count >= 4,
                      let first = Int(parts[1].dropFirst().prefix(while: \.isNumber)),
                      let second = Int(parts[2].dropFirst().prefix(while: \.isNumber)) else { continue }
                old = first
                new = second
                hunk = true
                kind = .hunk
            } else if hunk && text.hasPrefix("+") {
                after = new
                new += 1
                additions += 1
                kind = .added
            } else if hunk && text.hasPrefix("-") {
                before = old
                old += 1
                deletions += 1
                kind = .removed
            } else if hunk && text.hasPrefix(" ") {
                before = old
                after = new
                old += 1
                new += 1
                kind = .context
            } else {
                if text.hasPrefix("diff --") { hunk = false }
                kind = .header
            }
            largestLine = max(largestLine, before ?? 0, after ?? 0)
            lines.append(PatchLine(id: index, kind: kind, old: before, new: after, text: text))
        }
        align()
    }

    private mutating func align() {
        var index = lines.firstIndex { $0.kind == .hunk } ?? 0
        while index < lines.count {
            let start = index
            if lines[index].kind == .removed || lines[index].kind == .added {
                while index < lines.count, lines[index].kind == .removed { index += 1 }
                let middle = index
                while index < lines.count, lines[index].kind == .added { index += 1 }
                for offset in 0..<max(middle - start, index - middle) {
                    let left = start + offset < middle ? start + offset : nil
                    let right = middle + offset < index ? middle + offset : nil
                    if let left, let right { emphasize(left, right) }
                    split.append(Row(id: split.count, left: left, right: right))
                }
            } else {
                split.append(Row(id: split.count, left: index, right: index))
                index += 1
            }
            for number in start..<index { unified.append(Row(id: number, left: number, right: nil)) }
        }
    }

    private mutating func emphasize(_ left: Int, _ right: Int) {
        let a = lines[left].text.dropFirst(), b = lines[right].text.dropFirst()
        let prefix = zip(a, b).prefix(while: ==).count
        let suffix = zip(a.dropFirst(prefix).reversed(), b.dropFirst(prefix).reversed()).prefix(while: ==).count
        guard prefix + suffix > 0 else { return }
        for i in [left, right] {
            let value = lines[i].text
            let changed = value.dropFirst(1 + prefix).dropLast(suffix)
            if !changed.isEmpty { lines[i].emphasis = NSRange(changed.startIndex..<changed.endIndex, in: value) }
        }
    }
}
