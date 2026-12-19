import SwiftUI

struct SourceSymbol: Identifiable, Equatable {
    let name: String
    let line: Int
    var id: Int { line }
}

enum SourceSyntax {
    struct Token { let range: NSRange; let group: Int }
    struct Analysis { var tokens = [Token](); var symbols = [SourceSymbol]() }
    private static let keyword = "as|async|await|break|case|catch|class|const|continue|crate|def|default|defer|do|dyn|elif|else|enum|except|export|extends|false|False|final|finally|fn|for|from|func|function|guard|if|impl|import|in|interface|is|lambda|let|match|mod|move|mut|new|nil|None|null|of|override|pass|private|protocol|pub|public|raise|ref|return|self|Self|static|struct|super|switch|throw|throws|trait|true|True|try|type|use|var|where|while|with|yield"
    private static func pattern(_ hashes: Bool) -> NSRegularExpression {
        let comment = hashes ? "#[^\\n]*" : #"//[^\n]*|/\*[\s\S]*?\*/"#
        let strings = #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|\x60[^\x60]*\x60"#
        let expression = "(\(comment))|(\(strings))|(\\b(?:\(keyword))\\b)" +
            #"|(\b(?:0x[\da-fA-F]+|\d[\d_.]*)\b)|(\b[A-Z]\w*\b)|(\b[a-z_A-Z]\w*(?=[!(]))"#
        return try! NSRegularExpression(pattern: expression)
    }
    private static let hashTokens = pattern(true), slashTokens = pattern(false)
    private static let definitions = try! NSRegularExpression(pattern:
        #"\b(?:fn|def|func|function|class|struct|trait|enum|interface|protocol|type|mod)\s+([\w]+)"#)

    static func analyze(_ text: String, path: String) -> Analysis {
        var analysis = Analysis()
        guard text.utf8.count <= 512 * 1024 else { return analysis }
        let ext = (path as NSString).pathExtension
        let regex = ["py", "toml", "sh", "rb", "yaml", "yml", "zsh"].contains(ext) ? hashTokens : slashTokens
        let string = text as NSString
        let full = NSRange(location: 0, length: string.length)
        regex.enumerateMatches(in: text, range: full) { match, _, _ in
            guard let match else { return }
            for group in 1..<match.numberOfRanges where match.range(at: group).location != NSNotFound {
                analysis.tokens.append(Token(range: match.range, group: group))
            }
        }
        var last = 0, line = 1
        for match in definitions.matches(in: text, range: full).prefix(500) {
            let prefix = string.substring(with: NSRange(location: last, length: match.range.location - last))
            line += prefix.utf8.filter { $0 == 10 }.count
            last = match.range.location
            if analysis.symbols.last?.line != line {
                analysis.symbols.append(SourceSymbol(name: string.substring(with: match.range(at: 1)), line: line))
            }
        }
        return analysis
    }
}

@MainActor
final class CodeTextView: NSTextView, @MainActor NSTextStorageDelegate {
    weak var model: EditorModel?
    let vim = Vim()
    var engine: Neovim?
    var revision = 0
    var nativeOnly = false
    private var lines = SourceLines()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // makeNSView may run several layout passes before this view is mounted.
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window,
                  let model = self.model, model.editor === self, model.isSelected else { return }
            model.workspace?.reconcileEditorFocus(in: window)
        }
    }

    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        if editedMask.contains(.editedCharacters) { lines.invalidate(from: editedRange.location) }
    }

    func location(at offset: Int) -> SourceLocation {
        // Read TextKit's backing store directly. Gutter drawing calls this
        // for every visible row, including continuations of wrapped lines.
        lines.location(at: offset, in: textStorage?.mutableString ?? (string as NSString))
    }

    private var blockCaret: Bool {
        model?.workspace?.settings.vimEnabled == true && model?.mode != .insert && !hasMarkedText()
    }

    override var shouldDrawInsertionPoint: Bool { !blockCaret && super.shouldDrawInsertionPoint }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard blockCaret, window?.firstResponder === self, selectedRange().length == 0,
              let layoutManager, let textContainer, let font else { return }
        let at = selectedRange().location
        var box = layoutManager.extraLineFragmentRect
        if at < (string as NSString).length {
            let glyph = layoutManager.glyphIndexForCharacter(at: at)
            box = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        }
        box.origin.x += textContainerOrigin.x
        box.origin.y += textContainerOrigin.y
        box.size.width = ("M" as NSString).size(withAttributes: [.font: font]).width.rounded()
        box.size.height = layoutManager.defaultLineHeight(for: font)
        if model?.mode == .replace { box.origin.y = box.maxY - 3; box.size.height = 3 }
        if box.intersects(dirtyRect) {
            NSColor.white.setFill()
            box.fill(using: .difference)
        }
    }
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
    override func keyDown(with event: NSEvent) {
        if let model, model.tools.action != nil {
            if event.keyCode == 53 { model.dismissResults(); return }
            if !model.tools.items.isEmpty {
                switch event.keyCode {
                case 125: model.stepResult(1); return
                case 126: model.stepResult(-1); return
                case 36: model.pickResult(model.tools.index); return
                default: break
                }
            }
        }
        if let model, let settings = model.workspace?.settings, settings.vimEnabled, !hasMarkedText(),
           event.modifierFlags.intersection([.command, .option]).isEmpty,
           var key = event.characters, !key.isEmpty {
            if event.modifierFlags.contains(.control) {
                guard let letter = event.charactersIgnoringModifiers?.lowercased(), letter.count == 1 else { return }
                key = "<C-\(letter)>"
            } else if key == "<" { key = "<lt>" }
            if let special = [53: "<Esc>", 36: "<CR>", 76: "<CR>", 51: "<BS>", 117: "<Del>",
                              48: event.modifierFlags.contains(.shift) ? "<S-Tab>" : "<Tab>",
                              123: "<Left>", 124: "<Right>", 125: "<Down>", 126: "<Up>",
                              115: "<Home>", 119: "<End>", 116: "<PageUp>", 121: "<PageDown>"][Int(event.keyCode)] {
                key = special
            }
            if engine == nil, !nativeOnly, let executable = Neovim.executable {
                do { engine = try Neovim(self, executable: executable) }
                catch { nativeOnly = true }
            }
            if let engine {
                engine.enqueue(key)
                return
            }
            if vim.mode != .insert {
                switch event.keyCode {
                case 123: key = "h"
                case 124: key = "l"
                case 125: key = "j"
                case 126: key = "k"
                default: break
                }
            }
            let action = vim.handle(key, in: self, mappings: settings.vimMappings ?? "")
            if model.mode != vim.mode { model.mode = vim.mode }
            if let cursor = vim.visualCursor { model.updateCursor(at: cursor) }
            model.vimPrompt = vim.prompt
            needsDisplay = true
            switch action {
            case .writeQuit: model.save(closeAfter: true); return
            case .quit: model.closeFile(); return
            case .reload: Task { await model.load(discard: true) }; return
            case .unsupported: model.vimPrompt = "This command requires Neovim."; return
            case .handled: return
            case .save: model.save(); return
            case .files: model.workspace?.toggleFiles(for: model.pane); return
            case .focusFiles: model.workspace?.focusTree(model.pane); return
            case .find: model.find(); return
            case .native: break
            }
        }
        super.keyDown(with: event)
    }
    override func insertTab(_ sender: Any?) {
        if selectedRange().length > 0 { indent(outdent: false) }
        else { insertText("    ", replacementRange: selectedRange()) }
    }
    override func insertBacktab(_ sender: Any?) { indent(outdent: true) }
    private func indent(outdent: Bool) {
        let selection = selectedRange(), source = string as NSString
        let range = source.lineRange(for: selection)
        let original = source.substring(with: range) as NSString
        var offset = 0, delta = 0, result = ""
        while offset < original.length {
            let line = original.lineRange(for: NSRange(location: offset, length: 0))
            let text = original.substring(with: line)
            if outdent {
                let count = text.first == "\t" ? 1 : text.prefix(4).prefix { $0 == " " }.count
                if offset == 0 { delta = -count }
                result += text.dropFirst(count)
            } else {
                result += "    " + text
            }
            offset = NSMaxRange(line)
        }
        guard result != original as String else { return }
        breakUndoCoalescing()
        insertText(result, replacementRange: range)
        breakUndoCoalescing()
        if selection.length == 0 {
            setSelectedRange(NSRange(location: max(range.location, selection.location + delta), length: 0))
        } else { setSelectedRange(NSRange(location: range.location, length: (result as NSString).length)) }
    }
    override func insertNewline(_ sender: Any?) {
        let source = string as NSString
        let range = source.lineRange(for: NSRange(location: selectedRange().location, length: 0))
        let prefix = source.substring(with: NSRange(location: range.location, length: selectedRange().location - range.location))
        var spaces = String(prefix.prefix { $0 == " " || $0 == "\t" })
        if let end = prefix.last, "{[:".contains(end) { spaces += "    " }
        insertText("\n" + spaces, replacementRange: selectedRange())
    }

    func jump(line: Int, column: Int = 0) {
        let offset = lines.offset(of: SourceLocation(line: line, column: column), in: string as NSString)
        let range = NSRange(location: offset, length: 0)
        setSelectedRange(range)
        scrollRangeToVisible(range)
        window?.makeFirstResponder(self)
    }

    func updateTheme() {
        font = ThemeStore.shared.monospace.flatMap { NSFont(name: $0, size: 13) }
            ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        textColor = NSColor(Ink.text)
        insertionPointColor = NSColor(Ink.text)
        backgroundColor = NSColor(Ink.base)
        enclosingScrollView?.backgroundColor = backgroundColor
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    func reload(_ content: String) {
        resetVim()
        revision &+= 1
        let position = selectedRange().location
        let clip = enclosingScrollView?.contentView
        let origin = clip?.bounds.origin
        self.string = content
        history.removeAllActions()
        let length = (content as NSString).length
        setSelectedRange(NSRange(location: min(position, length), length: 0))
        model?.updateCursor(at: selectedRange().location)
        if let origin { clip?.scroll(to: origin) }
        enclosingScrollView?.verticalRulerView?.needsDisplay = true
    }

    func markProblems(_ issues: [FileItem]) {
        guard let layout = layoutManager else { return }
        let source = string as NSString
        let full = NSRange(location: 0, length: source.length)
        for attribute: NSAttributedString.Key in [.underlineStyle, .underlineColor, .toolTip] {
            layout.removeTemporaryAttribute(attribute, forCharacterRange: full)
        }
        for issue in issues {
            guard let point = issue.location, let span = lines.span(of: point.line, in: source),
                  span.length > 0 else { continue }
            let start = span.location
            let offset = min(max(0, point.column), span.length - 1)
            let end = max(offset + 1, min(span.length, issue.end ?? span.length))
            let range = source.rangeOfComposedCharacterSequences(for: NSRange(location: start + offset, length: end - offset))
            let shade = issue.severity == 2 ? NSColor.systemOrange : NSColor.systemRed
            layout.addTemporaryAttributes([
                .underlineStyle: NSUnderlineStyle.thick.union(.patternDot).rawValue,
                .underlineColor: shade, .toolTip: issue.snippet ?? "Problem"
            ], forCharacterRange: range)
        }
    }

    func highlight(_ analysis: SourceSyntax.Analysis) {
        guard let layout = layoutManager else { return }
        let colors = [NSColor(Ink.text)] + ThemeStore.shared.palette.syntax.map { NSColor(Color(hex: $0)) }
        let full = NSRange(location: 0, length: (string as NSString).length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        for token in analysis.tokens where NSMaxRange(token.range) <= full.length {
            layout.addTemporaryAttribute(.foregroundColor, value: colors[token.group], forCharacterRange: token.range)
        }
    }
}

@MainActor
final class LineNumbers: NSRulerView {
    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let text = clientView as? CodeTextView, let container = text.textContainer,
              let layout = text.layoutManager else { return }
        // AppKit can supply the entire backing layer as the dirty rect.
        // Never paint over a sibling text view or the editor toolbar.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let gutter = NSRect(x: bounds.minX, y: bounds.minY, width: min(bounds.width, ruleThickness), height: bounds.height)
        NSBezierPath(rect: gutter).addClip()
        NSColor(Ink.chrome).setFill()
        gutter.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor(Ink.muted)
        ]
        let cursor = text.model?.workspace?.settings.vimEnabled == true ? text.model?.cursor.line : nil
        let current: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor(Ink.accent)
        ]
        let origin = convert(text.textContainerOrigin, from: text).y
        func drawNumber(_ line: Int, at y: CGFloat) {
            let label = String(SourceLines.displayNumber(line, relativeTo: cursor)) as NSString
            let style = line == cursor ? current : attrs
            let x = gutter.maxX - 7 - label.size(withAttributes: style).width
            label.draw(at: NSPoint(x: x, y: origin + y + 1), withAttributes: style)
        }
        let area = text.visibleRect.offsetBy(dx: -text.textContainerOrigin.x, dy: -text.textContainerOrigin.y)
        let visible = layout.glyphRange(forBoundingRect: area, in: container)
        layout.enumerateLineFragments(forGlyphRange: visible) { bounds, _, _, glyphs, _ in
            let point = text.location(at: layout.characterIndexForGlyph(at: glyphs.location))
            if point.column == 0 { drawNumber(point.line, at: bounds.minY) }
        }
        // Empty documents and the insertion row after a final newline have no glyphs.
        if let cursor, layout.extraLineFragmentTextContainer === container,
           layout.extraLineFragmentRect.intersects(area),
           text.location(at: layout.textStorage?.length ?? 0).line == cursor {
            drawNumber(cursor, at: layout.extraLineFragmentRect.minY)
        }
    }
}

struct SourceView: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> NSScrollView {
        defer { DispatchQueue.main.async { model.focusEditor() } }
        if let scroll = model.sourceScroll { return scroll }
        let scroll = NSScrollView()
        scroll.clipsToBounds = true
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.backgroundColor = NSColor(Ink.base)
        let view = CodeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 320))
        view.isRichText = false
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.allowsUndo = true
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = .init(width: 1_000_000, height: 8_000_000)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = view.maxSize
        view.textContainerInset = NSSize(width: 6, height: 12)
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.updateTheme()
        view.string = model.text
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.delegate = model
        view.textStorage?.delegate = view
        view.model = model
        scroll.documentView = view
        let ruler = LineNumbers(scrollView: scroll, orientation: .verticalRuler)
        ruler.clipsToBounds = true
        ruler.clientView = view
        ruler.ruleThickness = 54
        scroll.verticalRulerView = ruler
        scroll.hasVerticalRuler = true
        scroll.rulersVisible = true
        model.sourceScroll = scroll
        model.colorize()
        if let saved = model.workspace?.settings.selections?[model.pane.id] {
            let length = (model.text as NSString).length
            if saved.location >= 0, saved.location <= length, saved.length >= 0, saved.length <= length - saved.location {
                view.setSelectedRange(saved)
                DispatchQueue.main.async { view.scrollRangeToVisible(view.selectedRange()) }
            }
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) { }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}
