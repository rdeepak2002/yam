import Foundation

struct PatchLine: Identifiable {
    enum Kind { case added, removed, context, header, hunk }
    let id: Int
    let kind: Kind
    let old, new: Int?
    let text: String
}

struct Patch {
    let hash: String
    var lines = [PatchLine]()
    var additions = 0
    var deletions = 0

    init(_ raw: String, hash: String) {
        self.hash = hash
        var old = 0, new = 0
        var hunk = false
        let split = (raw as NSString).components(separatedBy: "\n")
        for (index, row) in split.enumerated() {
            if index == split.count - 1 && row.isEmpty { break }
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
            lines.append(PatchLine(id: index, kind: kind, old: before, new: after, text: text))
        }
    }
}
