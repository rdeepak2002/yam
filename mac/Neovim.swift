import AppKit

/// Neovim runs as an in-memory key interpreter. AppKit keeps the document,
/// search, syntax, drafts and undo manager. Only YAM saves or closes a pane.
@MainActor
final class Neovim {
    static let executable: URL? = {
        for path in ["/opt/homebrew/bin/nvim", "/usr/local/bin/nvim", NSHomeDirectory() + "/.local/bin/nvim"]
            where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }()

    struct Request: Encodable, Sendable {
        var ticket = 0
        let key: String
        let rows, columns: Int
        var text: String?
        var row, column: Int?
        var mappings: [[String: String]]?
    }

    struct Reply: Decodable, Sendable {
        let mode: String
        let cursor, top: Int
        let anchor: Int?
        let text, prompt, action, error: String?
    }

    private weak var view: CodeTextView?
    private let io = DispatchQueue(label: "dev.yam.neovim", qos: .userInitiated)
    private let task = Process()
    private let input = Pipe(), output = Pipe()
    private var waiting = [String]()
    private var busy = false
    private var ticket = 0
    private var selection: NSRange?
    private var revision: Int?
    private var watchdog: Task<Void, Never>?

    init(_ view: CodeTextView, executable: URL) throws {
        self.view = view
        guard let resources = Bundle.main.resourceURL else { throw ProjectError("Missing editor resources.") }
        task.executableURL = executable
        task.currentDirectoryURL = resources
        task.arguments = ["-u", "NONE", "-i", "NONE", "-n", "--headless", "-c", "luafile editor.lua"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
    }

    deinit {
        if task.isRunning { task.terminate() }
    }

    func enqueue(_ key: String) {
        waiting.append(key)
        processNext()
    }

    private func processNext() {
        guard !busy, let view, !waiting.isEmpty else { return }
        busy = true
        let font = view.font ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        let height = max(1, view.layoutManager?.defaultLineHeight(for: font) ?? 16)
        let cell = ("M" as NSString).size(withAttributes: [.font: font]).width
        let key = waiting.removeFirst()
        var request = Request(key: key, rows: Int(max(2, min(9999, view.visibleRect.height / height))),
                              columns: Int(max(10, min(9999, view.visibleRect.width / max(cell, 1)))))
        ticket += 1
        request.ticket = ticket
        let edited = view.revision
        let range = view.selectedRange()
        if revision == nil {
            let bindings = VimBindings(view.model?.workspace?.settings.vimMappings ?? "")
            request.mappings = bindings.normal.map { from, action in
                var map = ["mode": "n", "lhs": from == " " ? "<Space>" : from]
                switch action {
                case .keys(let to): map["rhs"] = to
                case .files: map["action"] = "files"
                case .focusFiles: map["action"] = "focusFiles"
                case .save: map["action"] = "save"
                case .find: map["rhs"] = "/"
                }
                return map
            } + bindings.escape.map { ["mode": "i", "lhs": $0, "rhs": "<Esc>"] }
        }
        if revision != edited { request.text = view.string }
        if request.text != nil || selection != range {
            let prefix = (view.string as NSString).substring(to: range.location)
            request.row = 1 + prefix.utf8.filter { $0 == 10 }.count
            request.column = prefix.utf8.reversed().prefix { $0 != 10 }.count
        }
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.failed()
        }
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        io.async { [weak self, request] in
            let result = try? Self.exchange(request, writer: writer, reader: reader)
            DispatchQueue.main.async {
                guard let self, let view = self.view, view.engine === self else { return }
                self.watchdog?.cancel()
                guard let result else { self.failed(); return }
                self.busy = false
                // A reload, paste or mouse edit during transport takes priority.
                if view.revision == edited {
                    view.apply(result, scroll: key.hasPrefix("<C-") || key == "z" || key == "t" || key == "b")
                    self.revision = view.revision
                    self.selection = view.selectedRange()
                }
                self.processNext()
            }
        }
    }

    private nonisolated static func exchange(_ request: Request, writer: FileHandle,
                                             reader: FileHandle) throws -> Reply {
        try writer.write(contentsOf: JSONEncoder().encode(request) + Data([10]))
        var data = Data()
        while data.last != 10 {
            let chunk = reader.availableData
            guard !chunk.isEmpty, data.count + chunk.count <= 16 * 1024 * 1024 else {
                throw ProjectError("Unexpected editor reply.")
            }
            data.append(chunk)
        }
        struct Pending: Decodable { let ticket: Int; let waiting: Bool? }
        let pending = try JSONDecoder().decode(Pending.self, from: data)
        guard pending.ticket == request.ticket else { throw ProjectError("Out-of-order editor reply.") }
        if pending.waiting == true {
            return Reply(mode: "pending", cursor: 0, top: 0, anchor: nil, text: nil,
                         prompt: nil, action: nil, error: nil)
        }
        return try JSONDecoder().decode(Reply.self, from: data)
    }

    private func failed() {
        guard let view, view.engine === self else { return }
        if task.isRunning { task.terminate() }
        view.resetVim()
        view.nativeOnly = true
        view.model?.vimPrompt = "Neovim unavailable. Using built-in Vim keys."
    }
}

extension CodeTextView {
    func resetVim() {
        engine = nil
        nativeOnly = false
        vim.reset()
        model?.mode = .normal
        model?.vimPrompt = ""
        model?.updateCursor(at: selectedRange().location)
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
        needsDisplay = true
    }

    func apply(_ reply: Neovim.Reply, scroll: Bool) {
        guard let model, reply.mode != "pending" else { return }
        if let content = reply.text, !string.utf8.elementsEqual(content.utf8) {
            // Limit the replacement to the affected characters, so the ruler,
            // native undo and text storage retain the rest of the file.
            let before = string as NSString, after = content as NSString
            let prefix = before.commonPrefix(with: content, options: .literal).utf16.count
            var end = before.length, stop = after.length
            while end > prefix, stop > prefix, before.character(at: end - 1) == after.character(at: stop - 1) {
                end -= 1
                stop -= 1
            }
            if end < before.length, before.rangeOfComposedCharacterSequence(at: end).location < end {
                let extra = NSMaxRange(before.rangeOfComposedCharacterSequence(at: end)) - end
                end += extra
                stop += extra
            }
            insertText(after.substring(with: NSRange(location: prefix, length: stop - prefix)),
                       replacementRange: NSRange(location: prefix, length: end - prefix))
        }
        let document = string
        func point(_ bytes: Int) -> Int {
            let utf8 = document.utf8
            guard bytes >= 0, let index = utf8.index(utf8.startIndex, offsetBy: bytes, limitedBy: utf8.endIndex),
                  let utf16 = index.samePosition(in: document.utf16) else { return document.utf16.count }
            return document.utf16.distance(from: document.utf16.startIndex, to: utf16)
        }
        let cursor = point(reply.cursor)
        model.mode = reply.anchor != nil ? .visual : reply.mode.hasPrefix("i") ? .insert :
            reply.mode.hasPrefix("R") ? .replace : reply.mode == "c" ? .command : .normal
        model.vimPrompt = reply.prompt ?? reply.error ?? ""
        let text = document as NSString
        var range = NSRange(location: cursor, length: 0)
        if let anchor = reply.anchor {
            let from = point(anchor)
            let last = max(cursor, from), first = min(cursor, from)
            let end = last == text.length ? last : NSMaxRange(text.rangeOfComposedCharacterSequence(at: last))
            range = NSRange(location: first, length: end - first)
            if reply.mode == "V" { range = text.lineRange(for: range) }
        }
        setSelectedRange(range)
        // An AppKit selection is ordered. Visual mode can move the caret
        // to either end without changing that range (Vim's o command).
        if reply.anchor != nil { model.updateCursor(at: cursor) }
        if scroll, let layoutManager, let container = textContainer, let clip = enclosingScrollView?.contentView {
            let top = point(reply.top)
            if top < text.length {
                let glyph = layoutManager.glyphIndexForCharacter(at: top)
                var origin = clip.bounds.origin
                origin.y = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minY
                clip.scroll(to: origin)
                enclosingScrollView?.reflectScrolledClipView(clip)
            }
        }
        scrollRangeToVisible(NSRange(location: cursor, length: 0))
        needsDisplay = true
        switch reply.action {
        case "save": model.save()
        case "writeQuit": model.save(closeAfter: true)
        case "quit": model.closeFile()
        case "reload": Task { await model.load(discard: true) }
        case "files": model.workspace?.toggleFiles(for: model.pane)
        case "focusFiles": model.workspace?.focusTree(model.pane)
        case "right", "down": model.workspace?.create(reply.action == "right" ? "split" : "down", from: model.pane.id)
        case "next", "previous": model.workspace?.nextPane(reply.action == "next" ? 1 : -1)
        case "unsupported": model.vimPrompt = "This command needs a full Neovim terminal."
        default: break
        }
    }
}
