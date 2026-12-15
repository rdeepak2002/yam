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
