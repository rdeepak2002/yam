import SwiftUI

struct ProjectSidebar: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    let compact: Bool
    @State private var project: ProjectService
    @State private var query = ""
    @State private var findText = false
    @State private var refreshing = 0
    @State private var entries: [String: [FileItem]] = [:]
    @State private var revisions = [String: String]()
    @State private var expanded = Set<String>()
    @State private var loading = Set<String>()
    @State private var error: String?
    @State private var partial = false
    private var key: ProjectKey { ProjectKey(pane) }
    private var storageKey: String { key.host + ":" + key.directory }
    private var searching: Bool { !query.isEmpty }
    private var requestID: String { "\(refreshing)/\(findText)/\(query)" }

    init(workspace: Workspace, pane: Node, compact: Bool) {
        self.workspace = workspace
        self.pane = pane
        self.compact = compact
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
                ToolButton("arrow.clockwise", "Refresh", size: 22) { refreshing += 1 }
                ToolButton("xmark", "Hide File Tree  ⌘⇧E", size: 22) { workspace.setTree(false, for: pane) }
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
                    .onSubmit { if searching, let first = entries[""]?.first { open(first) } }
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
        }.padding(.horizontal, 3).task(id: requestID) { await load() }
            .task(id: requestID) { await monitorFolders() }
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

    private func open(_ item: FileItem, builtIn: Bool = false) {
        workspace.openFile(key, item, builtIn: builtIn, compact: compact)
    }

    private func row(_ item: FileItem) -> some View {
        let folder = item.folder == true
        let active = pane.source == item.path
        return Button {
            if folder {
                if expanded.remove(item.path) == nil {
                    expanded.insert(item.path)
                    if entries[item.path] == nil { Task { await loadFolder(item.path) } }
                }
                remember()
            } else { open(item) }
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
                    Button("Open in Built-in Editor") { open(item, builtIn: true) }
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
            if requestID == id {
                entries[path] = result.items ?? []
                revisions[path] = result.revision
            }
        } catch { if requestID == id { self.error = error.localizedDescription } }
    }

    private func monitorFolders() async {
        guard !searching else { return }
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(key.host == "local" ? 1 : 3))
                guard entries[""] != nil, !NSApp.isHidden else { continue }
                let visible = flatten(entries[""] ?? []).filter { expanded.contains($0.path) }
                let names = [""] + visible.prefix(255).map(\.path)
                let stamps = Dictionary(uniqueKeysWithValues: names.map { ($0, revisions[$0] ?? "") })
                let encoded = String(decoding: try JSONEncoder().encode(stamps), as: UTF8.self)
                let result = try await project.request("folders", ["revisions": encoded])
                try Task.checkCancellation()
                for (path, listing) in result.folders ?? [:] where (revisions[path] ?? "") == stamps[path] {
                    entries[path] = listing.items
                    revisions[path] = listing.revision
                    if listing.items == nil { expanded.remove(path) }
                }
            } catch {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func load() async {
        error = nil
        entries.removeAll()
        revisions.removeAll()
        expanded.removeAll()
        do {
            if searching { try await Task.sleep(for: .milliseconds(240)) }
            let op = !searching ? "files" : findText ? "find" : "search"
            let result = try await project.request(op, ["query": query])
            try Task.checkCancellation()
            entries[""] = result.items ?? []
            revisions[""] = result.revision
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
