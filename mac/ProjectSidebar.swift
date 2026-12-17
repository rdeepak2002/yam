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
    @State private var ready = false
    @State private var error: String?
    @State private var partial = false
    @State private var cursor: String?
    @State private var focused = false
    @State private var digits = ""
    @State private var pendingG = false
    @FocusState private var filtering: Bool
    private var vim: Bool { workspace.settings.vimEnabled }
    private var model: EditorModel? { workspace.editors[pane.id] }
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
                    .contextMenu { Button("Refresh Files") { refreshing &+= 1 } }
                if focused && !digits.isEmpty { Text(digits).foregroundStyle(Ink.accent) }
                Spacer()
                if compact, let model, pane.source.isEmpty || workspace.state?.tab.root.children == nil || workspace.zoom != nil {
                    EditorShortcutsButton(model: model)
                }
                ToolButton("folder.badge.plus", "Open Folder…") { workspace.openFolder(key) }
                if workspace.settings.editor?.custom == true {
                    ToolButton("square.and.pencil", "Open Project in Editor") { workspace.openFile(key) }
                }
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
                    .focused($filtering)
                    .onChange(of: filtering) {
                        if filtering { model?.wantsTree = false; model?.treeKeys.removeAll() }
                    }
                    .onExitCommand { query = ""; focusTree() }
                    .onMoveCommand { direction in if direction == .down { focusTree() } }
                    .help(findText ? "Find in Files  ⌘⇧F" : "Go to File  ⌘⇧O")
                    .onSubmit { if searching, let first = entries[""]?.first { open(first) } }
                ToolButton("text.magnifyingglass", findText ? "Search Filenames  ⌘⇧O" : "Find in Files  ⌘⇧F", selected: findText) { findText.toggle() }
            }.padding(.leading, 6)
            if let error {
                ProjectNotice(error: error, loading: "") { refreshing += 1 }
            } else if ready, let root = entries[""] {
                if root.isEmpty {
                    Text(searching ? "No matches" : "This folder is empty")
                        .font(.callout).foregroundStyle(Ink.muted).padding(10)
                    Spacer()
                } else {
                    fileList(flatten(root))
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

    private func fileList(_ items: [FileItem]) -> some View {
        let index = items.firstIndex { $0.id == cursor } ?? items.firstIndex { $0.path == pane.source } ?? 0
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                        row(item, offset: offset, index: index).id(item.id)
                    }
                    if partial { Text("Showing a subset. Narrow your search.").foregroundStyle(Ink.muted).padding(7) }
                }.padding(.horizontal, 2)
            }
            .background(TreeKeys(model: model, focusChanged: { value in
                focused = value
                if !value { digits = ""; pendingG = false }
            }, key: { event in
                handle(event, items, items.firstIndex { $0.id == cursor } ?? index)
            }))
            .onChange(of: cursor) { if let cursor { proxy.scrollTo(cursor) } }
            .onChange(of: focused) { if focused { proxy.scrollTo(items[index].id) } }
        }
    }

    private func focusTree() {
        if let model {
            model.wantsTree = false
            model.treeKeys.removeAll()
            if let tree = model.tree { tree.window?.makeFirstResponder(tree) }
        }
    }

    private func activate(_ item: FileItem, newTab: Bool = false) {
        cursor = item.id
        if item.folder == true {
            focusTree()
            if expanded.remove(item.path) == nil {
                expanded.insert(item.path)
                if entries[item.path] == nil { Task { await loadFolder(item.path) } }
            }
            remember()
        } else { open(item, newTab: newTab) }
    }

    private func handle(_ event: NSEvent, _ items: [FileItem], _ index: Int) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        let key: String
        switch event.keyCode {
        case 125: key = "j"
        case 126: key = "k"
        case 123: key = "h"
        case 124: key = "l"
        case 36, 76: key = "o"
        case 53:
            if !digits.isEmpty || pendingG { digits = ""; pendingG = false }
            else if !pane.source.isEmpty { workspace.toggleTreeFocus(pane) }
            return true
        default:
            guard vim, let typed = event.characters else { return false }
            key = typed
        }
        if Int(key) != nil {
            if digits.count < 5 { digits += key }
            return true
        }
        if key == "g" && !pendingG { pendingG = true; return true }
        defer { digits = ""; pendingG = false }
        let count = max(1, Int(digits) ?? 1)
        let item = items[index]
        func select(_ row: Int) { cursor = items[min(items.count - 1, max(0, row))].id }
        switch key {
        case "j": select(index + count)
        case "k": select(index - count)
        case "g": select(count - 1)
        case "G": select(digits.isEmpty ? items.count - 1 : count - 1)
        case "o": activate(item)
        case "t": activate(item, newTab: true)
        case "l":
            if item.folder == true && expanded.contains(item.path) {
                if items.indices.contains(index + 1), items[index + 1].path.hasPrefix(item.path + "/") { select(index + 1) }
            } else { activate(item) }
        case "h":
            if expanded.contains(item.path) { activate(item) }
            else {
                let parent = (item.path as NSString).deletingLastPathComponent
                if let target = items.first(where: { $0.path == parent }) { cursor = target.id }
            }
        case "/": filtering = true
        default: break
        }
        return true
    }

    private func flatten(_ items: [FileItem]) -> [FileItem] {
        items.flatMap { item -> [FileItem] in
            guard expanded.contains(item.path), let children = entries[item.path] else { return [item] }
            return [item] + flatten(children)
        }
    }

    private func open(_ item: FileItem, builtIn: Bool = false, newTab: Bool = false) {
        let native = builtIn || MediaKind(item.path) != nil || workspace.settings.editor?.custom != true
        if native && !newTab {
            model?.openFromTree(item, compact: compact)
        } else {
            workspace.openFile(key, item, builtIn: native, compact: compact, newTab: newTab)
        }
    }

    private func row(_ item: FileItem, offset: Int, index: Int) -> some View {
        let folder = item.folder == true
        let active = focused ? index == offset : pane.source == item.path
        return Button {
            let event = NSApp.currentEvent
            let newTab = event?.type == .leftMouseUp && event?.modifierFlags.contains(.command) == true
            activate(item, newTab: newTab)
        } label: {
            HStack(spacing: 5) {
                if vim {
                    Text(String(focused && offset != index ? abs(offset - index) : offset + 1))
                        .monospacedDigit().font(.caption).foregroundStyle(active ? Ink.accent : Ink.muted)
                        .frame(minWidth: 20, alignment: .trailing)
                }
                Color.clear.frame(width: max(0, indent(item) - 7), height: 1)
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
            }.padding(.trailing, 4).frame(minHeight: 26)
                .padding(.vertical, findText && searching ? 3 : 0)
                .background(active ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(item.path)
            .accessibilityIdentifier("project.row.\(item.id)")
            .contextMenu {
                if folder {
                    Button("Open as Project") {
                        workspace.openFolder(key, directory: key.directory + "/" + item.path)
                    }
                } else {
                    Button("Open in This Panel") { open(item, builtIn: true) }
                    Button("Open in New Tab") { open(item, builtIn: true, newTab: true) }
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
            let child = parent.isEmpty ? String(name) : parent + "/" + name
            guard entries[parent]?.contains(where: { $0.path == child && $0.folder == true }) == true else { break }
            parent = child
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
                guard !NSApp.isHidden else { continue }
                if error != nil {
                    try await Task.sleep(for: .seconds(2))
                    await load()
                    continue
                }
                guard let root = entries[""] else { continue }
                // Keep each remote round trip bounded, even with a large tree.
                let visible = flatten(root).filter { $0.folder == true && expanded.contains($0.path) }
                let names = [""] + visible.map(\.path)
                for start in stride(from: 0, to: names.count, by: 256) {
                    let batch = names[start..<min(names.count, start + 256)]
                    let stamps = Dictionary(uniqueKeysWithValues: batch.map { ($0, revisions[$0] ?? "") })
                    let encoded = String(decoding: try JSONEncoder().encode(stamps), as: UTF8.self)
                    let result = try await project.request("folders", ["revisions": encoded])
                    try Task.checkCancellation()
                    for (path, listing) in result.folders ?? [:] where (revisions[path] ?? "") == stamps[path] {
                        if path.isEmpty && listing.items == nil { throw ProjectError("Waiting for the project folder.") }
                        entries[path] = listing.items
                        revisions[path] = listing.revision
                        if listing.items == nil { expanded.remove(path) }
                    }
                }
            } catch {
                if Task.isCancelled { return }
                self.error = error.localizedDescription
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func load() async {
        ready = false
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
            try Task.checkCancellation()
            ready = true
            if entries[""]?.isEmpty == true { model?.wantsTree = false; model?.treeKeys.removeAll() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        if error != nil { model?.wantsTree = false; model?.treeKeys.removeAll() }
    }
}

/// Route unmodified keys only while the outline itself has focus. The search
/// field, terminal, editor, web views and other panes handle their own input.
final class TreeKeyView: NSView {
    weak var model: EditorModel?
    var key: ((NSEvent) -> Bool)?
    var focusChanged: ((Bool) -> Void)?
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        if window != nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, let model, model.isSelected, model.wantsTree || model.pane.source.isEmpty else { return }
                model.focusEditor()
            }
        }
    }
    override func becomeFirstResponder() -> Bool { focusChanged?(true); return true }
    override func resignFirstResponder() -> Bool { focusChanged?(false); return true }
    override func keyDown(with event: NSEvent) {
        if key?(event) != true { super.keyDown(with: event) }
    }
}

private struct TreeKeys: NSViewRepresentable {
    let model: EditorModel?
    let focusChanged: (Bool) -> Void
    let key: (NSEvent) -> Bool
    func makeNSView(context: Context) -> TreeKeyView {
        let view = TreeKeyView()
        view.model = model
        model?.tree = view
        return view
    }
    func updateNSView(_ view: TreeKeyView, context: Context) {
        view.focusChanged = focusChanged
        view.key = key
    }
    static func dismantleNSView(_ view: TreeKeyView, coordinator: ()) {
        view.focusChanged = nil
        view.key = nil
    }
}
