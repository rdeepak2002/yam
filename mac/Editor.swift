import SwiftUI

@MainActor
final class EditorModel: NSObject, ObservableObject, NSTextViewDelegate {
    struct Draft: Codable {
        let path, host, folder, text, hash: String
    }
    weak var workspace: Workspace?
    // Keep the AppKit document, its selection and undo manager together
    // when SwiftUI removes a hidden tab from the window.
    var sourceScroll: NSScrollView?
    var editor: CodeTextView? { sourceScroll?.documentView as? CodeTextView }
    @Published private(set) var pane: Node
    let project: ProjectService
    var text = ""
    private var closingRevision: Int?
    private var pendingFolder: String?
    weak var previewView: NSView?
    var media: MediaKind? { MediaKind(pane.source) }
    private var original = ""
    private var baseHash = ""
    private var revision: String?
    @Published private(set) var diskNotice: String?
    @Published var problems: [FileItem] = []
    var diagnosticsTask: Task<Void, Never>?
    private var tintTask: Task<Void, Never>?
    private var draftTask: Task<Void, Never>?
    @Published var tools = CodeResults()
    var lookup: Task<Void, Never>?
    @Published var ready = false
    @Published var issue: String?
    @Published var dirty = false
    @Published var saving = false
    @Published var symbols: [SourceSymbol] = []
    @Published var position = "1:1"
    @Published var mode: Vim.Mode = .normal
    @Published var vimPrompt = ""
    weak var tree: TreeKeyView?
    var wantsTree = false
    var treeKeys = [NSEvent]()
    var isSelected: Bool { workspace?.state?.pane.id == pane.id }
    var draftURL: URL { Paths.root.appendingPathComponent("draft-\(pane.id).json") }

    init(_ pane: Node, workspace: Workspace) {
        self.pane = pane
        self.workspace = workspace
        project = ProjectService(ProjectKey(pane))
    }
    func takeJump() -> SourceLocation? { workspace?.jumps.removeValue(forKey: pane.id) }
    func focusEditor() {
        if isSelected, wantsTree || pane.source.isEmpty {
            guard let tree, let window = tree.window, window.makeFirstResponder(tree) else { return }
            wantsTree = false
            let keys = treeKeys
            treeKeys.removeAll()
            for key in keys where window.firstResponder === tree { tree.keyDown(with: key) }
            return
        }
        if isSelected, let previewView, let window = previewView.window {
            window.makeFirstResponder(previewView)
            return
        }
        guard isSelected, let editor, let window = editor.window else { return }
        if let point = takeJump() { editor.jump(line: point.line, column: point.column) }
        else { window.makeFirstResponder(editor) }
    }

    func load(discard: Bool = false) async {
        guard !saving, media == nil else { return }
        let draft = (try? Data(contentsOf: draftURL)).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) }
        guard !discard || !dirty || confirmReload() else { return }
        issue = nil
        do {
            let reply = try await project.request("read", ["path": pane.source])
            try Task.checkCancellation()
            revision = reply.revision
            diskNotice = nil
            original = reply.text ?? ""
            text = original
            baseHash = reply.hash ?? ""
            if !discard, let draft, draft.path == pane.source, draft.folder == pane.directory,
               draft.host == pane.machine, draft.text.utf8.elementsEqual(original.utf8) == false {
                text = draft.text
                if draft.hash != baseHash {
                    baseHash = draft.hash
                    issue = "Recovered edits. The disk file also changed. Copy your edits before reloading."
                }
            }
            dirty = !text.utf8.elementsEqual(original.utf8)
            if !dirty { try? FileManager.default.removeItem(at: draftURL) }
            if let editor {
                editor.resetVim()
                editor.revision &+= 1
                editor.string = text
                editor.undoManager?.removeAllActions()
                colorize()
            }
            ready = true
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    /// The worker checks metadata on the project host. An unchanged file
    /// costs one stamp, even on SSH. A new inode also detects atomic saves.
    func watch() async {
        while !Task.isCancelled {
            do {
                try await Task.sleep(for: .seconds(pane.machine == "local" ? 1 : 2))
                guard ready, !saving, editor?.window != nil, !NSApp.isHidden else { continue }
                let prior = revision
                let result = try await project.request("read", ["path": pane.source, "revision": prior ?? ""])
                try Task.checkCancellation()
                guard revision == prior, !saving else { continue }
                guard let content = result.text, let hash = result.hash else { continue }
                revision = result.revision
                if content.utf8.elementsEqual(text.utf8) {
                    original = content
                    baseHash = hash
                    diskNotice = nil
                    if dirty { dirty = false; flush() }
                } else if hash == baseHash {
                    diskNotice = nil
                } else if dirty || editor?.hasMarkedText() == true {
                    diskNotice = "Changed on disk. Your unsaved edits are still open."
                    if !dirty { revision = nil }
                } else {
                    diskNotice = nil
                    baseHash = hash
                    original = content
                    text = content
                    dismissResults()
                    editor?.reload(content)
                    colorize()
                }
            } catch {
                guard !Task.isCancelled else { return }
                revision = nil
                diskNotice = "Waiting for \(pane.display) on \(project.key.label). \(error.localizedDescription)"
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    private func confirmReload() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Discard unsaved edits and reload \(pane.display)?"
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard and Reload")
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// Vim owns the document. Only YAM's panel controls close the split or tab.
    func closeFile(replacingWith folder: String? = nil) {
        guard let workspace, !saving, !pane.source.isEmpty, ready || folder != nil || media != nil else { return }
        if dirty {
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(pane.display)” before closing the file?"
            alert.informativeText = folder == nil ? "The editor and project folder will stay open." : "The new folder will open in this panel."
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Changes")
            switch alert.runModal() {
            case .alertFirstButtonReturn: save(closeAfter: true, replacingWith: folder); return
            case .alertThirdButtonReturn: break
            default: return
            }
        }
        // An empty editor normally defaults to showing Files. Remember an
        // implicit hidden tree too, so :q never opens a sidebar unexpectedly.
        pendingFolder = folder
        closingRevision = editor?.revision
        workspace.setTree(workspace.treeVisible(pane), for: pane)
        workspace.send(["--from", pane.id, "navigate", ""])
    }

    /// Wait for the workspace to confirm before releasing the document or its draft.
    func finishClosingFile(_ empty: Node) {
        let folder = pendingFolder
        pendingFolder = nil
        // A stale navigation event or an edit made while the command was
        // in flight must never discard text the user didn't confirm.
        if dirty && (closingRevision == nil || editor?.revision != closingRevision) {
            closingRevision = nil
            workspace?.send(["--from", pane.id, "navigate", pane.source])
            return
        }
        closingRevision = nil
        dismissResults()
        diagnosticsTask?.cancel()
        tintTask?.cancel()
        draftTask?.cancel()
        editor?.resetVim()
        editor?.delegate = nil
        editor?.model = nil
        sourceScroll = nil
        dirty = false
        flush()
        ready = false
        text = ""
        original = ""
        baseHash = ""
        revision = nil
        symbols = []
        problems = []
        diskNotice = nil
        pane = empty
        if let folder { workspace?.replaceFolder(empty, directory: folder) }
        else { workspace?.focusView(empty.id) }
    }

    func save(closeAfter: Bool = false, replacingWith folder: String? = nil) {
        guard !saving, media == nil else { return }
        guard dirty else {
            if closeAfter { closeFile(replacingWith: folder) }
            return
        }
        let snapshot = text
        saving = true
        issue = nil
        Task {
            defer { saving = false }
            do {
                let reply = try await project.request("save", ["path": pane.source, "hash": baseHash, "text": snapshot])
                revision = nil
                diskNotice = nil
                baseHash = reply.hash ?? ""
                original = snapshot
                dirty = !text.utf8.elementsEqual(snapshot.utf8)
                flush()
                if closeAfter, !dirty, issue == nil {
                    saving = false
                    closeFile(replacingWith: folder)
                }
            } catch { issue = error.localizedDescription }
        }
    }

    func flush() {
        draftTask?.cancel()
        guard ready else { return }
        do {
            if dirty {
                let draft = Draft(path: pane.source, host: pane.machine, folder: pane.directory, text: text, hash: baseHash)
                try JSONEncoder().encode(draft).write(to: draftURL, options: .atomic)
            } else if FileManager.default.fileExists(atPath: draftURL.path) {
                try FileManager.default.removeItem(at: draftURL)
            }
        } catch { issue = "Could not preserve this draft. \(error.localizedDescription)" }
    }

    func textDidChange(_ notification: Notification) {
        guard let editor else { return }
        editor.revision &+= 1
        dismissResults()
        text = editor.string
        dirty = !text.utf8.elementsEqual(original.utf8)
        if !dirty && diskNotice != nil { revision = nil }
        editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        colorize()
        draftTask?.cancel()
        draftTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            self?.flush()
        }
    }
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let editor else { return }
        if workspace?.settings.vimEnabled == true { editor.needsDisplay = true }
        let loc = editor.selectedRange().location
        let source = editor.string as NSString
        guard loc <= source.length else { return }
        let point = editor.location(at: loc)
        position = "\(point.line):\(1 + point.column)"
    }
    func colorize() {
        scheduleDiagnostics()
        tintTask?.cancel()
        let snapshot = text, path = pane.source
        tintTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(65)) } catch { return }
            let analysis = await Task.detached { SourceSyntax.analyze(snapshot, path: path) }.value
            guard !Task.isCancelled else { return }
            self?.editor?.highlight(analysis)
            self?.symbols = analysis.symbols
        }
    }
    func find() {
        guard let editor else { return }
        editor.window?.makeFirstResponder(editor)
        let action = NSMenuItem()
        action.tag = NSTextFinder.Action.showFindInterface.rawValue
        editor.performTextFinderAction(action)
    }
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var workspace: Workspace
    @State private var attempt = 0
    @State private var treeWidth: CGFloat = 204
    @State private var dragStart: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let show = workspace.treeVisible(model.pane)
            let narrow = proxy.size.width < 450
            HStack(spacing: 0) {
                if show {
                    ProjectSidebar(workspace: workspace, pane: model.pane, compact: narrow)
                        .frame(width: narrow ? proxy.size.width : min(treeWidth, proxy.size.width - 240))
                        .background(Ink.chrome)
                    if !narrow {
                        SplitDivider(verticalStack: false, onDrag: { dx, done in
                            if dragStart == nil { dragStart = treeWidth }
                            treeWidth = max(168, min(380, (dragStart ?? treeWidth) + dx))
                            if done { dragStart = nil }
                        }, reset: { treeWidth = 204 }).frame(width: 7)
                    }
                }
                if !show || !narrow {
                    document.frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                }
            }
        }.background(Ink.base).font(.system(size: 12)).foregroundStyle(Ink.text)
            .onChange(of: workspace.settings.vimEnabled) {
                model.editor?.resetVim()
            }
            .onChange(of: workspace.settings.vimMappings) { model.editor?.resetVim() }
    }

    @ViewBuilder private var toolbar: some View {
        if workspace.state?.tab.root.children == nil || workspace.zoom != nil {
            GeometryReader { geometry in
                EditorToolbar(model: model, node: model.pane, width: geometry.size.width, split: false)
                    .padding(.horizontal, 10).frame(height: 30)
            }.frame(height: 30).background(Ink.chrome)
            Divider()
        }
    }

    private var document: some View {
        Group {
            if model.pane.source.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "folder").font(.system(size: 36)).foregroundStyle(Ink.accent)
                    Text(model.project.key.name).font(.title2)
                    Text("Choose a file in the project tree or press ⌘⇧O to search by name.").foregroundStyle(Ink.muted)
                    HStack {
                        if !workspace.treeVisible(model.pane) {
                            Button("Show Files") { workspace.setTree(true, for: model.pane) }
                        }
                        Button("Open Folder…") { workspace.openFolder(model.project.key) }
                        EditorShortcutsButton(model: model)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let kind = model.media {
                VStack(spacing: 0) {
                    toolbar
                    MediaPreview(model: model, kind: kind).id(model.pane.id)
                }
            } else if model.ready {
                VStack(spacing: 0) {
                    toolbar
                    if let issue = model.issue {
                        Text(issue).foregroundStyle(Ink.amber).textSelection(.enabled).padding(8)
                    }
                    if let notice = model.diskNotice {
                        HStack {
                            Text(notice).foregroundStyle(Ink.amber).lineLimit(2)
                            Spacer()
                            Button("Reload…") { Task { await model.load(discard: true) } }
                                .disabled(model.saving)
                        }.padding(7)
                    }
                    SourceView(model: model).clipped().task { await model.watch() }
                    if !model.vimPrompt.isEmpty {
                        Text(model.vimPrompt).font(.system(size: 13, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(6).background(Ink.chrome)
                    }
                    if model.tools.action != nil { CodePanel(model: model) }
                }
                .onChange(of: workspace.jumps[model.pane.id]) {
                    model.focusEditor()
                }
            } else {
                ProjectNotice(error: model.issue, loading: "Opening \(model.pane.display) on \(model.project.key.label)…") { attempt += 1 }
                    .task(id: attempt) { await model.load() }
            }
        }.background(Ink.base).font(.system(size: 12)).foregroundStyle(Ink.text)
    }
}

/// In a split, share the pane's title row. In a single pane, the tab has
/// already supplied the filename, so show only the containing folder.
struct EditorToolbar: View {
    @ObservedObject var model: EditorModel
    let node: Node
    let width: CGFloat
    let split: Bool

    private var pathLabel: String {
        if split { return node.label.isEmpty ? node.source : node.label }
        let parent = (node.source as NSString).deletingLastPathComponent
        return parent.isEmpty ? model.project.key.name : parent
    }

    @ViewBuilder private var symbols: some View {
        ForEach(model.symbols) { symbol in
            Button("\(symbol.name)    \(symbol.line)") { model.jump(to: SourceLocation(line: symbol.line, column: 0)) }
        }
    }

    var body: some View {
        HStack(spacing: 5) {
            ToolButton("folder", "Toggle File Tree  ⌘⇧E", size: 22, selected: model.workspace?.treeVisible(node) == true) {
                model.workspace?.toggleFiles(for: node)
            }
            EditorShortcutsButton(model: model)
            Text(width < 195 && split ? node.display : pathLabel)
                .lineLimit(1).truncationMode(.middle).help(node.directory + "/" + node.source)
            if model.media == nil {
                if model.saving { ProgressView().controlSize(.mini) }
                else if model.dirty { Circle().fill(Ink.amber).frame(width: 7, height: 7).help("Unsaved edits") }
                if width >= 375 && !model.symbols.isEmpty {
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(Ink.muted)
                    Menu("Symbols") { symbols }.menuStyle(.borderlessButton).fixedSize()
                }
                Spacer(minLength: 0)
                if model.workspace?.settings.vimEnabled == true {
                    Text(width < 290 ? String(model.mode.rawValue.prefix(1)) : model.mode.rawValue)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5).padding(.vertical, 2).foregroundStyle(Ink.accent)
                        .background(Ink.selected, in: RoundedRectangle(cornerRadius: 4))
                        .help("Vim · ⌥⌘K for active shortcuts")
                }
                if !model.problems.isEmpty {
                    Button { model.run(.diagnostics) } label: {
                        Label(String(model.problems.count), systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(Color.red)
                    }.buttonStyle(.plain).help(model.problems.first?.snippet ?? "Problems")
                }
                if width > 450 {
                    Text(model.position).foregroundStyle(Ink.muted).monospacedDigit()
                }
                if width >= 375 {
                    CodeMenu(model: model)
                    ToolButton("magnifyingglass", "Find  ⌘F", size: 22) { model.find() }
                    ToolButton("arrow.clockwise", "Reload from Disk", size: 22) { Task { await model.load(discard: true) } }
                        .disabled(model.saving)
                    ToolButton("square.and.arrow.down", "Save  ⌘S", size: 22) { model.save() }
                        .disabled(!model.dirty || model.saving)
                } else {
                    Menu {
                        if !model.symbols.isEmpty { Menu("Symbols") { symbols } }
                        CodeCommands(model: model)
                        Divider()
                        Button("Find  ⌘F") { model.find() }
                        Button("Reload from Disk") { Task { await model.load(discard: true) } }.disabled(model.saving)
                        Button("Save  ⌘S") { model.save() }.disabled(!model.dirty || model.saving)
                    } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
                        .menuStyle(.borderlessButton).fixedSize().help("Editor tools and symbols")
                }
            } else {
                Spacer(minLength: 0)
                ToolButton("xmark", "Close Preview", size: 22) { model.closeFile() }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).font(.system(size: 12))
    }
}
