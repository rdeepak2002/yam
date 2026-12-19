import AppKit

@main
struct VimTests {
    @MainActor final class Text: NSTextView {
        let history = UndoManager()
        override var undoManager: UndoManager? { history }
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        let input = Text(frame: NSRect(x: 0, y: 0, width: 640, height: 400))
        input.allowsUndo = true
        input.isRichText = false
        let vim = Vim()
        let mappings = "nnoremap H ^\nnnoremap L $\ninoremap jk <Esc>\nnnoremap <Space> :NERDTreeToggle<CR>\n:!ignored"
        precondition(VimBindings(mappings).unsupported == [5])
        let custom = mappings + "\nnnoremap j k\nnnoremap g :w<CR>\nnnoremap <Space> :NERDTreeFocus<CR>"
        let groups = EditorKeyGroup.groups(vim: true, mappings: custom)
        func has(_ group: String, _ action: String, _ key: String) -> Bool {
            groups.contains { $0.title == group && $0.rows.contains { $0 == (action, key) } }
        }
        precondition(has("Custom Vim mappings · Normal", "Focus the file tree", "Space"))
        precondition(has("Custom Vim mappings · Insert", "Return to Normal mode", "jk"))
        precondition(has("Custom Vim mappings · Normal", "Move up  (k)", "j"))
        precondition(!has("Vim · Normal", "Move down", "j"))
        precondition(!has("Vim · Normal", "First line", "gg"))
        precondition(has("File tree", "First or last row", "gg   G"))
        precondition(has("File tree", "Open here", "o"))
        precondition(has("File tree", "Open in a new tab", "t"))
        precondition(EditorKeyGroup.groups(vim: true, mappings: custom, search: "ignored").isEmpty)
        let basic = EditorKeyGroup.groups(vim: false, mappings: custom)
        precondition(basic.first?.rows.first?.1 == "⌃N" && !basic.contains { $0.title.contains("Vim") })
        if case .focusFiles = vim.handle(" ", in: input, mappings: custom) {} else { preconditionFailure() }
        func keys(_ values: String) {
            for value in values {
                if case .native = vim.handle(String(value), in: input, mappings: mappings) {
                    input.insertText(String(value), replacementRange: input.selectedRange())
                }
            }
        }
        input.string = "first\n  second\n👩‍💻work\nlast\n"
        input.setSelectedRange(NSRange(location: 0, length: 0))
        keys("2jx")
        precondition(input.string == "first\n  second\nwork\nlast\n")
        keys("u")
        precondition(input.string.contains("👩‍💻"))
        _ = vim.handle("<C-r>", in: input, mappings: mappings)
        precondition(!input.string.contains("👩‍💻"))
        keys("2GH")
        precondition(input.selectedRange().location == 8)
        keys("L")
        precondition(input.selectedRange().location == 13)
        keys("A!jk")
        precondition(vim.mode == .normal && input.string.contains("second!\n"))
        keys("ggyyGp")
        precondition(input.string.hasSuffix("last\nfirst\n"))
        keys("gg2dd")
        precondition(input.string == "work\nlast\nfirst\n")
        keys("0vld")
        precondition(input.string == "rk\nlast\nfirst\n")
        if case .files = vim.handle(" ", in: input, mappings: mappings) { }
        else { preconditionFailure("Tree mapping") }
        input.string = String(repeating: "line\n", count: 80)
        keys("gg5")
        _ = vim.handle("<C-d>", in: input, mappings: mappings)
        precondition(input.selectedRange().location == 25)
        _ = vim.handle("<C-u>", in: input, mappings: mappings)
        precondition(input.selectedRange().location == 0)
        keys("v2j")
        precondition(input.selectedRange().location == 0 && vim.visualCursor == 10)
        _ = vim.handle("<Esc>", in: input, mappings: mappings)
        precondition(vim.visualCursor == nil)
        keys("3Gvk")
        precondition(vim.visualCursor == 5)
        _ = vim.handle("<Esc>", in: input, mappings: mappings)
        for command in [":q", ":q!", ":quit"] {
            keys(command)
            if case .quit = vim.handle("<CR>", in: input, mappings: mappings) { }
            else { preconditionFailure("Close document with \(command)") }
        }
        keys(":wq")
        if case .writeQuit = vim.handle("<CR>", in: input, mappings: mappings) { }
        else { preconditionFailure("Write and quit") }
        print("Vim paging, Ex commands, Unicode, mappings, editing, yank, visual, undo and redo passed")
    }
}
