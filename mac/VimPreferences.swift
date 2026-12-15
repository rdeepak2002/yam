import SwiftUI

struct VimPreferences: View {
    @ObservedObject var workspace: Workspace
    @State private var issue: String?

    var body: some View {
        let text = workspace.settings.vimMappings ?? ""
        let invalid = VimBindings(text).unsupported
        VStack(alignment: .leading, spacing: 6) {
            Text(Neovim.executable != nil
                ? "Using Neovim for editing. Press ⌃N for the file tree, ⌃D or ⌃U to scroll, and :q to close the file or :wq to save it first. The editor stays open. Use a terminal for plugins and shell commands."
                : "Basic Vim keys. Try i, Esc, ⌃D, ⌃U, :wq or ⌃N for the file tree. Install Neovim for the full motion and text object engine.")
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("Custom Vim mappings") {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Use one mapping per line. Only supported nnoremap and inoremap entries are read. Scripts never run.")
                        .fixedSize(horizontal: false, vertical: true)
                    TextEditor(text: Binding(get: { workspace.settings.vimMappings ?? "" },
                                             set: { workspace.settings.vimMappings = String($0.prefix(16384)) }))
                        .font(.system(.body, design: .monospaced))
                        .frame(height: 82).padding(4)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Ink.border))
                    HStack {
                        Button("Import mappings…", action: importMappings)
                        Button("Try examples") {
                            workspace.settings.vimMappings = "nnoremap H ^\nnnoremap L $\ninoremap jk <Esc>\nnnoremap <Space> :NERDTreeToggle<CR>"
                        }.disabled(!text.isEmpty)
                    }
                    if !invalid.isEmpty {
                        Text("Unsupported lines skipped · " + invalid.prefix(10).map(String.init).joined(separator: ", "))
                            .foregroundStyle(Ink.amber)
                    }
                    if let issue { Text(issue).foregroundStyle(Ink.amber) }
                }.padding(.top, 6)
            }
        }.font(.callout).foregroundStyle(Ink.muted)
    }

    private func importMappings() {
        let panel = NSOpenPanel()
        panel.showsHiddenFiles = true
        panel.prompt = "Import mappings"
        panel.message = "Choose a vimrc file. Only supported mappings will be added to your preferences."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max <= 262144 else {
                issue = "Choose a file smaller than 256 KB."
                return
            }
            let source = try String(contentsOf: url, encoding: .utf8)
            let lines = source.components(separatedBy: .newlines)
            let unsupported = Set(VimBindings(source).unsupported)
            let valid = lines.enumerated().compactMap { index, line -> String? in
                guard !unsupported.contains(index + 1),
                      let first = line.first(where: { !$0.isWhitespace }), first != "\"" else { return nil }
                return line
            }
            let old = workspace.settings.vimMappings ?? ""
            let value = ([old] + valid).filter { !$0.isEmpty }.joined(separator: "\n")
            guard value.count <= 16384 else { issue = "Too many mappings. Import a smaller selection."; return }
            workspace.settings.vimMappings = value
            issue = "Added \(valid.count) mappings. Skipped \(unsupported.count) unsupported lines."
        } catch { issue = error.localizedDescription }
    }
}
