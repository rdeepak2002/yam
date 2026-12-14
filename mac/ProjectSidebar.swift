import SwiftUI

struct ProjectSidebar: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    @State private var project: ProjectService
    @State private var query = ""
    @State private var findText = false
    @State private var refreshing = 0
    @State private var entries: [String: [FileItem]] = [:]
    @State private var expanded = Set<String>()
    @State private var loading = Set<String>()
    @State private var error: String?
    @State private var partial = false
    private var key: ProjectKey { ProjectKey(pane) }
    private var storageKey: String { key.host + ":" + key.directory }
    private var searching: Bool { !query.isEmpty }
    private var requestID: String { "\(refreshing)/\(findText)/\(query)" }

    init(workspace: Workspace, pane: Node) {
        self.workspace = workspace
        self.pane = pane
        _project = State(initialValue: ProjectService(ProjectKey(pane)))
    }

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 3) {
                Text("Files").fontWeight(.semibold)
                Spacer()
                ToolButton("folder.badge.plus", "Open Folder…") { workspace.openFolder(key) }
                if workspace.settings.editor?.custom == true {
                    ToolButton("square.and.pencil", "Open Project in Editor") { workspace.openFile(key) }
                }
                ToolButton("arrow.clockwise", "Refresh") { refreshing += 1 }
            }.frame(height: 32).padding(.leading, 8)
            HStack {
                Label(key.name, systemImage: key.host == "local" ? "folder" : "network")
                    .lineLimit(1).truncationMode(.middle).help(key.directory)
                Spacer(minLength: 2)
                Text(key.label).lineLimit(1).foregroundStyle(Ink.muted)
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 8)
            HStack(spacing: 2) {
                TextField(findText ? "Find in files" : "Search filenames", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .help(findText ? "Find in Files  ⌘⇧F" : "Go to File  ⌘⇧O")
                    .onSubmit { if searching, let first = entries[""]?.first { workspace.openFile(key, first) } }
                ToolButton("text.magnifyingglass", findText ? "Search Filenames  ⌘⇧O" : "Find in Files  ⌘⇧F", selected: findText) { findText.toggle() }
            }.padding(.leading, 6)
            if let error {
                ProjectNotice(error: error, loading: "") { refreshing += 1 }
            } else if let root = entries[""] {
                if root.isEmpty {
                    Text(searching ? "No matches" : "This folder is empty")
                        .font(.callout).foregroundStyle(Ink.muted).padding(10)
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(flatten(root)) { item in row(item) }
                            if partial { Text("Showing a subset. Narrow your search.").foregroundStyle(Ink.muted).padding(7) }
                        }.padding(.horizontal, 2)
                    }
                }
            } else {
                ProjectNotice(error: nil, loading: "Loading from \(key.label)…") { }
            }
        }.padding(.trailing, 2).task(id: requestID) { await load() }
            .onChange(of: key) {
                project = ProjectService(key)
                Task { await revealSelection() }
            }
    }

    private func flatten(_ items: [FileItem]) -> [FileItem] {
        items.flatMap { item -> [FileItem] in
            guard expanded.contains(item.path), let children = entries[item.path] else { return [item] }
            return [item] + flatten(children)
        }
    }

    private func row(_ item: FileItem) -> some View {
        let folder = item.folder == true
        let active = workspace.state?.pane.type == "editor" && workspace.state?.pane.source == item.path
        return Button {
            if folder {
                if expanded.remove(item.path) == nil {
                    expanded.insert(item.path)
                    if entries[item.path] == nil { Task { await loadFolder(item.path) } }
                }
                remember()
            } else { workspace.openFile(key, item) }
        } label: {
            HStack(spacing: 5) {
                if loading.contains(item.path) { ProgressView().controlSize(.mini) }
                else if folder {
                    Image(systemName: expanded.contains(item.path) ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10)).frame(width: 10)
                }
                Image(systemName: item.symbol).frame(width: 16).foregroundStyle(folder ? Ink.muted : Ink.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(searching ? item.path : item.name).lineLimit(1).truncationMode(.middle)
                    if let snippet = item.snippet, let line = item.line {
                        Text("\(line)  \(snippet)").foregroundStyle(Ink.muted).font(.caption).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }.padding(.trailing, 4).padding(.leading, indent(item)).frame(minHeight: 26)
                .padding(.vertical, findText && searching ? 3 : 0)
                .background(active ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(item.path)
            .contextMenu {
                if folder {
                    Button("Open as Project") {
                        workspace.openFolder(key, directory: key.directory + "/" + item.path)
                    }
                } else {
                    Button("Open in Built-in Editor") { workspace.openFile(key, item, builtIn: true) }
                }
                Button("Copy Relative Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.path, forType: .string)
                }
            }
    }

    private func indent(_ item: FileItem) -> CGFloat {
        if searching { return 6 }
        return min(72, CGFloat(item.path.split(separator: "/").count - 1) * 13) + (item.folder == true ? 6 : 21)
    }

    private func remember() {
        var folders = workspace.settings.expandedFolders ?? [:]
        folders[storageKey] = expanded
        workspace.settings.expandedFolders = folders
    }

    private func revealSelection() async {
        guard !searching, pane.type == "editor" else { return }
        var parent = ""
        for name in pane.source.split(separator: "/").dropLast() {
            parent = parent.isEmpty ? String(name) : parent + "/" + name
            expanded.insert(parent)
            if entries[parent] == nil { await loadFolder(parent) }
        }
        if !Task.isCancelled && !expanded.isEmpty { remember() }
    }

    private func loadFolder(_ path: String) async {
        guard loading.insert(path).inserted else { return }
        let id = requestID
        defer { loading.remove(path) }
        do {
            let result = try await project.request("files", ["path": path])
            if requestID == id { entries[path] = result.items ?? [] }
        } catch { if requestID == id { self.error = error.localizedDescription } }
    }

    private func load() async {
        error = nil
        entries.removeAll()
        expanded.removeAll()
        do {
            if searching { try await Task.sleep(for: .milliseconds(240)) }
            let op = !searching ? "files" : findText ? "find" : "search"
            let result = try await project.request(op, ["query": query])
            try Task.checkCancellation()
            entries[""] = result.items ?? []
            partial = result.partial ?? false
            if !searching {
                expanded = workspace.settings.expandedFolders?[storageKey] ?? []
                for path in expanded.sorted() {
                    try Task.checkCancellation()
                    let parent = (path as NSString).deletingLastPathComponent
                    if entries[parent]?.contains(where: { $0.path == path && $0.folder == true }) == true {
                        await loadFolder(path)
                    }
                }
                await revealSelection()
            }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
