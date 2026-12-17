import SwiftUI

struct EditorShortcutsButton: View {
    let model: EditorModel
    var body: some View {
        ToolButton("keyboard", "Editor Shortcuts  ⌥⌘K", size: 22) {
            model.workspace?.focus(model.pane.id)
            model.workspace?.editorShortcuts = true
        }
    }
}

struct EditorShortcuts: View {
    @ObservedObject var workspace: Workspace
    @State private var query = ""
    @FocusState private var searching: Bool
    var body: some View {
        let groups = EditorKeyGroup.groups(vim: workspace.settings.vimEnabled,
                                           mappings: workspace.settings.vimMappings ?? "", search: query)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Editor Shortcuts", systemImage: "keyboard").font(.title2.bold())
                Spacer()
                Button("Done") { workspace.editorShortcuts = false }.keyboardShortcut(.cancelAction)
            }
            TextField("Search actions or keys", text: $query).textFieldStyle(.roundedBorder)
                .focused($searching).onAppear { searching = true }
            if groups.isEmpty {
                Text("No matching shortcuts").foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(groups) { group in
                            VStack(alignment: .leading, spacing: 7) {
                                Text(group.title).font(.headline).foregroundStyle(Ink.accent)
                                Divider()
                                ForEach(group.rows.indices, id: \.self) { index in
                                    let row = group.rows[index]
                                    HStack {
                                        Text(row.0)
                                        Spacer(minLength: 14)
                                        Text(row.1).font(.system(.body, design: .monospaced))
                                            .padding(.horizontal, 8).padding(.vertical, 3)
                                            .background(Ink.selected, in: RoundedRectangle(cornerRadius: 5))
                                    }
                                }
                            }
                        }
                    }.padding(.trailing, 12)
                }
            }
            Text("⌃ Control     ⇧ Shift     ⌥ Option     ⌘ Command").font(.caption).foregroundStyle(Ink.muted)
        }.padding(22).frame(width: 510, height: 540).foregroundStyle(Ink.text).background(Ink.base)
    }
}
