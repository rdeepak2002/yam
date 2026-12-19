import AppKit

/// Parse data only. Never evaluate Ex commands, source a file, or invoke a shell.
struct VimBindings {
    enum Action: Equatable {
        case keys(String), files, focusFiles, save, find
    }
    var normal: [String: Action] = [:]
    var escape = Set<String>()
    var unsupported = [Int]()

    init(_ text: String) {
        for (offset, line) in text.components(separatedBy: .newlines).enumerated() {
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let directive = parts.first, !directive.hasPrefix("\"") else { continue }
            if parts.count == 3 {
                let lhs = parts[1] == "<Space>" ? " " : parts[1]
                let rhs = parts[2]
                if directive == "inoremap", rhs.lowercased() == "<esc>", (1...2).contains(lhs.count) {
                    escape.insert(lhs)
                    continue
                }
                if directive == "nnoremap", lhs.count == 1 {
                    switch rhs {
                    case ":NERDTreeToggle<CR>": normal[lhs] = .files
                    case ":NERDTreeFocus<CR>": normal[lhs] = .focusFiles
                    case ":w<CR>": normal[lhs] = .save
                    case "/": normal[lhs] = .find
                    case "gg", "dd", "yy", "cc": normal[lhs] = .keys(rhs)
                    default:
                        if rhs.count == 1 && "hjklwbe0^$GxipPaAIoOuvDC".contains(rhs) { normal[lhs] = .keys(rhs) }
                        else { unsupported.append(offset + 1) }
                    }
                    continue
                }
            }
            unsupported.append(offset + 1)
        }
    }
}

/// The text system owns the document, input methods, undo stack and selection.
/// Commands use UTF-16 offsets and advance by composed character sequences.
@MainActor
final class Vim {
    enum Mode: String { case normal = "Normal", insert = "Insert", visual = "Visual", command = "Command", replace = "Replace" }
    enum Result { case handled, native, files, focusFiles, save, find, writeQuit, quit, reload, unsupported }
    private(set) var prompt = ""
    private var scrollRows: Int?
    private(set) var mode = Mode.normal
    private var prefix = ""
    private var count = 0
    private var anchor: Int?
    private var cursor = 0
    var visualCursor: Int? { anchor == nil ? nil : cursor }
    private var register = ""
    private var wholeLines = false
    private var prior: (String, Int, TimeInterval)?
    private var bindings = VimBindings("")
    private var source = ""

    func reset() {
        prompt = ""
        mode = .normal
        anchor = nil
        prior = nil
        count = 0
        prefix = ""
    }

    func handle(_ key: String, in view: NSTextView, mappings: String = "",
                time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Result {
        if source != mappings { source = mappings; bindings = VimBindings(mappings); prior = nil }
        let text = view.string as NSString
        let selection = view.selectedRange()
        if key == "<Esc>" {
            let start = mode == .insert ? max(line(selection.location, text).lowerBound, previous(selection.location, text)) : selection.location
            reset()
            view.breakUndoCoalescing()
            place(start, in: view)
            return .handled
        }
        if mode == .command {
            if key == "<BS>" {
                if prompt.count == 1 { reset() } else { prompt.removeLast() }
            } else if key == "<CR>" {
                let value = prompt.dropFirst().trimmingCharacters(in: .whitespaces)
                reset()
                switch value {
                case "w", "write": return .save
                case "wq", "x", "exit": return .writeQuit
                case "q", "q!", "quit": return .quit
                case "e", "e!", "edit": return .reload
                case "NERDTreeToggle": return .files
                case "NERDTreeFocus": return .focusFiles
                case "$": return command("G", view)
                default:
                    if let number = Int(value), (1...9999).contains(number) {
                        count = number
                        return command("G", view)
                    }
                    return .unsupported
                }
            } else if key.count == 1 && prompt.count < 256 { prompt += key }
            return .handled
        }
        if mode == .insert {
            if bindings.escape.contains(key) { return handle("<Esc>", in: view, mappings: mappings) }
            if let (first, offset, stamp) = prior, time - stamp < 0.55,
               bindings.escape.contains(first + key), selection.length == 0,
               selection.location == offset + (first as NSString).length,
               text.substring(with: NSRange(location: offset, length: selection.location - offset)) == first {
                view.deleteBackward(nil)
                return handle("<Esc>", in: view, mappings: mappings)
            }
            prior = (key, selection.location, time)
            return .native
        }

        if mode == .normal, let action = bindings.normal[key] {
            switch action {
            case .files: reset(); return .files
            case .focusFiles: reset(); return .focusFiles
            case .save: reset(); return .save
            case .find: reset(); return .find
            case .keys(let keys):
                for character in keys { _ = command(String(character), view) }
                return .handled
            }
        }
        return command(key, view)
    }

    private func previous(_ offset: Int, _ text: NSString) -> Int {
        offset > 0 && offset <= text.length ? text.rangeOfComposedCharacterSequence(at: offset - 1).location : 0
    }

    private func next(_ offset: Int, _ text: NSString) -> Int {
        offset < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: offset)) : text.length
    }

    private func line(_ offset: Int, _ text: NSString) -> Range<Int> {
        var start = 0, end = 0
        text.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: offset, length: 0))
        return start..<end
    }

    private func place(_ offset: Int, in view: NSTextView) {
        let text = view.string as NSString
        let position = min(max(0, offset), text.length)
        cursor = position < text.length ? text.rangeOfComposedCharacterSequence(at: position).location : position
        if mode != .insert {
            let row = line(cursor, text)
            if cursor == row.upperBound && !row.isEmpty { cursor = previous(cursor, text) }
        }
        let target: NSRange
        if let anchor {
            let first = min(cursor, anchor)
            target = NSRange(location: first, length: next(min(text.length, max(cursor, anchor)), text) - first)
        } else { target = NSRange(location: cursor, length: 0) }
        view.setSelectedRange(target)
        view.scrollRangeToVisible(target)
    }

    private func replace(_ range: NSRange, _ string: String, in view: NSTextView) {
        view.breakUndoCoalescing()
        view.insertText(string, replacementRange: range)
        view.breakUndoCoalescing()
    }

    private func command(_ key: String, _ view: NSTextView) -> Result {
        let text = view.string as NSString
        let selection = view.selectedRange()
        let at = anchor == nil ? selection.location : min(cursor, text.length)
        let row = line(at, text)
        if let digit = Int(key), digit != 0 || count > 0 {
            count = min(count * 10 + digit, 9999)
            return .handled
        }
        let n = max(1, count)
        if prefix.isEmpty, ["g", "d", "c", "y"].contains(key), !(mode == .visual && key != "g") {
            prefix = key
            return .handled
        }
        let action = prefix + key
        prefix = ""
        let numbered = count > 0
        count = 0
        var pos = at
        switch action {
        case ":":
            mode = .command
            prompt = ":"
            return .handled
        case "<C-d>", "<C-u>", "<C-f>", "<C-b>", "<C-e>", "<C-y>":
            let font = view.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            let height = max(1, view.layoutManager?.defaultLineHeight(for: font) ?? 16)
            let rows = Int(max(1, min(9999, view.visibleRect.height / height)))
            let down = ["<C-d>", "<C-f>", "<C-e>"].contains(action)
            let steps: Int
            if action == "<C-d>" || action == "<C-u>" {
                if numbered { scrollRows = n }
                steps = scrollRows ?? max(1, rows / 2)
            } else if action == "<C-e>" || action == "<C-y>" { steps = n }
            else { steps = max(1, rows - 2) * n }
            if let clip = view.enclosingScrollView?.contentView {
                let delta = height * CGFloat(down ? steps : -steps)
                clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + delta))
                view.enclosingScrollView?.reflectScrolledClipView(clip)
            }
            if action == "<C-e>" || action == "<C-y>" { return .handled }
            count = min(steps, 9999)
            return command(down ? "j" : "k", view)
        case "h", "l", "j", "k", "0", "$", "^", "w", "b", "e", "G", "gg":
            switch action {
            case "0": pos = row.lowerBound
            case "$": pos = row.upperBound
            case "^":
                pos = row.lowerBound
                while pos < row.upperBound && [9, 32].contains(text.character(at: pos)) { pos += 1 }
            case "j", "k", "gg", "G":
                let column = at - row.lowerBound
                let absolute = action == "gg" || action == "G"
                if absolute { pos = 0 }
                let steps = absolute ? n - 1 : n
                if action == "G" && !numbered {
                    pos = line(previous(text.length, text), text).lowerBound
                } else {
                    for _ in 0..<steps {
                        let span = text.lineRange(for: NSRange(location: pos, length: 0))
                        if action == "k" {
                            guard span.location > 0 else { break }
                            pos = line(span.location - 1, text).lowerBound
                        } else {
                            guard NSMaxRange(span) < text.length else { break }
                            pos = NSMaxRange(span)
                        }
                    }
                }
                let destination = line(pos, text)
                pos = min(destination.upperBound, destination.lowerBound + (absolute ? 0 : column))
            case "h", "l":
                for _ in 0..<n { pos = action == "h" ? max(row.lowerBound, previous(pos, text)) : min(row.upperBound, next(pos, text)) }
            default:
                for _ in 0..<n {
                    let forward = action != "b"
                    if action == "w" {
                        if pos < text.length && !whitespace(pos, text) {
                            pos = view.textStorage?.nextWord(from: pos, forward: true) ?? pos
                        }
                        while pos < text.length && whitespace(pos, text) { pos = next(pos, text) }
                    } else {
                        if action == "e" { pos = next(pos, text) }
                        pos = view.textStorage?.nextWord(from: pos, forward: forward) ?? pos
                        if action == "e" { pos = previous(pos, text) }
                    }
                }
            }
        case "i", "I", "A", "a", "o", "O":
            reset()
            mode = .insert
            view.breakUndoCoalescing()
            if action == "I" { _ = command("^", view); return .handled }
            if action == "a" { pos = min(row.upperBound, next(at, text)) }
            if action == "A" { pos = row.upperBound }
            if action == "O" || action == "o" {
                let indent = text.substring(with: NSRange(row)).prefix { $0 == " " || $0 == "\t" }
                pos = action == "o" ? row.upperBound : row.lowerBound
                let value = action == "o" ? "\n" + String(indent) : String(indent) + "\n"
                replace(NSRange(location: pos, length: 0), String(value), in: view)
                pos += indent.count + (action == "o" ? 1 : 0)
            }
        case "v":
            if mode == .visual { reset() } else { mode = .visual; anchor = at }
        case "dd", "yy", "cc", "x", "D", "C", "y", "d", "c":
            let change = action.hasPrefix("c") || action == "C"
            wholeLines = ["dd", "yy", "cc"].contains(action)
            var range = selection
            if wholeLines {
                range = text.lineRange(for: NSRange(location: at, length: 0))
                for _ in 1..<n where NSMaxRange(range) < text.length {
                    range = NSUnionRange(range, text.lineRange(for: NSRange(location: NSMaxRange(range), length: 0)))
                }
                if change && NSMaxRange(range) > range.location {
                    range.length = line(NSMaxRange(range) - 1, text).upperBound - range.location
                }
            } else if mode != .visual {
                var end = at
                for _ in 0..<n { end = min(row.upperBound, next(end, text)) }
                range = NSRange(location: at, length: max(0, (action == "D" || action == "C" ? row.upperBound : end) - at))
            }
            register = text.substring(with: range)
            reset()
            if change { mode = .insert }
            if !action.hasPrefix("y") { replace(range, "", in: view) }
            pos = range.location
        case "p", "P":
            guard !register.isEmpty, register.utf16.count * n <= 2_097_152 else { return .handled }
            var value = register
            if wholeLines && !value.hasSuffix("\n") { value += "\n" }
            let after = action == "p"
            if mode != .visual {
                pos = wholeLines ? (after ? NSMaxRange(text.lineRange(for: selection)) : row.lowerBound) :
                    (after ? min(row.upperBound, next(at, text)) : at)
            }
            let needsBreak = wholeLines && after && pos == text.length && pos > 0 && !text.hasSuffix("\n")
            let content = (needsBreak ? "\n" : "") + String(repeating: value, count: n)
            replace(mode == .visual ? selection : NSRange(location: pos, length: 0), content, in: view)
            reset()
            if needsBreak { pos += 1 }
        case "u", "<C-r>":
            reset()
            view.breakUndoCoalescing()
            if action == "u" { view.undoManager?.undo() } else { view.undoManager?.redo() }
            pos = view.selectedRange().location
        case "/": return .find
        case "<C-n>": return .files
        default: return .handled
        }
        place(pos, in: view)
        return .handled
    }

    private func whitespace(_ offset: Int, _ text: NSString) -> Bool {
        guard let scalar = UnicodeScalar(text.character(at: offset)) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
