import Foundation

/// Shared by the in-pane reference and Settings. Only show mappings the
/// editor accepts. File-tree bindings are independent of normal-mode maps.
struct EditorKeyGroup: Identifiable {
    typealias Row = (String, String)
    let title: String
    let rows: [Row]
    var id: String { title }

    static func groups(vim: Bool, mappings: String, search: String = "") -> [Self] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        var output = [Self]()
        func section(_ name: String, _ rows: [Row]) {
            let matches = rows.filter {
                query.isEmpty || [name, $0.0, $0.1].joined(separator: " ").localizedCaseInsensitiveContains(query)
            }
            if !matches.isEmpty { output.append(Self(title: name, rows: matches)) }
        }
        section("Files and focus", [
            ("Move between file tree and editor", "⌃N"), ("Show or hide the file tree", "⇧⌘E"),
            ("Return from the tree to the file", "Esc"), ("Go to file", "⇧⌘O"), ("Find in files", "⇧⌘F"),
            ("Previous or next panel", "⌘[   ⌘]"), ("Zoom or restore a split", "⌘↩"),
            ("Editor shortcuts", "⌥⌘K")
        ])
        let bindings = VimBindings(vim ? mappings : "")
        let normal: [Row] = [
            ("Move left", "h"), ("Move down", "j"), ("Move up", "k"), ("Move right", "l"),
            ("Next word", "w"), ("Previous word", "b"), ("End of word", "e"),
            ("Start of line", "0"), ("First non-space", "^"), ("End of line", "$"),
            ("First line", "gg"), ("Last line", "G"), ("Insert before cursor", "i"),
            ("Insert at first non-space", "I"), ("Append after cursor", "a"), ("Append at end", "A"),
            ("Open line below", "o"), ("Open line above", "O"), ("Visual selection", "v"),
            ("Delete character", "x"), ("Delete line", "dd"), ("Copy line", "yy"), ("Change line", "cc"),
            ("Delete to end of line", "D"), ("Change to end of line", "C"),
            ("Paste after", "p"), ("Paste before", "P"), ("Undo", "u"), ("Search", "/")
        ]
        if vim {
            func display(_ key: String) -> String { key.replacingOccurrences(of: " ", with: "Space") }
            section("Custom Vim mappings · Normal", bindings.normal.sorted { $0.key < $1.key }.map { key, action in
                let label: String
                switch action {
                case .keys(let rhs): label = normal.first(where: { $0.1 == rhs }).map { $0.0 + "  (" + rhs + ")" } ?? rhs
                case .files: label = "Show or hide the file tree"
                case .focusFiles: label = "Focus the file tree"
                case .save: label = "Save file"
                case .find: label = "Search"
                }
                return (label, display(key))
            })
            section("Custom Vim mappings · Insert", bindings.escape.sorted().map { ("Return to Normal mode", display($0)) })
        }
        var tree: [Row] = [("Select a row", "↑   ↓"), ("Expand or collapse", "→   ←"),
                           ("Open here or toggle folder", "Return"), ("Open in a new tab", "⌘ Click")]
        if vim {
            tree += [("Move up or down", "k   j"), ("Move five rows", "5k   5j"), ("Collapse or expand", "h   l"),
                     ("Open here", "o"), ("Open in a new tab", "t"), ("First or last row", "gg   G"),
                     ("Go to row 12", "12G"), ("Filter filenames", "/")]
        }
        section("File tree", tree)
        section("Editing", [
            ("Save file", "⌘S"), ("Find in file", "⌘F"), ("Indent", "Tab"), ("Unindent", "⇧Tab"),
            ("Undo", "⌘Z"), ("Redo", "⇧⌘Z"), ("Select all", "⌘A"), ("Cut", "⌘X"), ("Copy", "⌘C"), ("Paste", "⌘V")
        ])
        section("Code intelligence", [
            ("Go to declaration", "⌘B"), ("Find usages", "⌥F7"), ("Go to implementation", "⌃⌘B"),
            ("Go to type declaration", "⌃⌘T"), ("Parameter info", "⌃⌘P"), ("Back or forward", "⌃⌘←   ⌃⌘→"),
            ("Code completion", "⌃Space"), ("Quick documentation", "⌃J"),
            ("Select a result", "↑   ↓"), ("Open result", "Return"), ("Dismiss results", "Esc")
        ])
        guard vim else { return output }
        section("Vim · Normal", normal.filter { bindings.normal[String($0.1.prefix(1))] == nil } + [
            ("Return to Normal mode", "Esc"), ("Redo", "⌃R"), ("Half page down or up", "⌃D   ⌃U"),
            ("Page down or up", "⌃F   ⌃B"), ("Scroll down or up", "⌃E   ⌃Y")
        ])
        if bindings.normal[":"] == nil {
            section("Vim · Commands", [
                ("Save", ":w"), ("Close file and keep the panel", ":q"), ("Save and close file", ":wq"),
                ("Reload file", ":e"), ("Go to line 12", ":12"), ("Focus file tree", ":NERDTreeFocus"),
                ("Toggle file tree", ":NERDTreeToggle")
            ])
            section("Neovim · Panels", [("Split right", ":vs"), ("Split down", ":sp"), ("Next panel", ":bn"), ("Previous panel", ":bp")])
        }
        return output
    }
}
