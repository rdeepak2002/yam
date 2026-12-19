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
    enum Destination {
        case empty, folder(String), file(FileItem, compact: Bool)
        var path: String {
            if case let .file(item, _) = self { return item.path }
            return ""
        }
    }
    private var pendingNavigation: (destination: Destination, revision: Int?)?
    private var documentGeneration = 0
    @Published var previewRefresh = 0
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
    @Published private(set) var cursor = SourceLocation(line: 1, column: 0)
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
        guard !saving, media == nil, !pane.source.isEmpty else { return }
        let generation = documentGeneration
        let draft = (try? Data(contentsOf: draftURL)).flatMap { try? JSONDecoder().decode(Draft.self, from: $0) }
        guard !discard || !dirty || confirmReload() else { return }
        let editRevision = editor?.revision
        if discard { issue = nil }
        do {
            let reply = try await project.request("read", ["path": pane.source])
            try Task.checkCancellation()
            guard generation == documentGeneration, !saving else { return }
            // The user can keep typing while an SSH reload is in flight.
            if discard && (editor?.revision != editRevision || editor?.hasMarkedText() == true) { return }
            issue = nil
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
        } catch { if !Task.isCancelled && generation == documentGeneration { issue = error.localizedDescription } }
    }

    // An agent may open a generated file before the first build completes.
    func waitForDocument() async {
        let generation = documentGeneration
        while !Task.isCancelled && !ready && documentGeneration == generation {
            if !NSApp.isHidden { await load() }
            if ready { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    /// The worker checks metadata on the project host. An unchanged file
    /// costs one stamp, even on SSH. A new inode also detects atomic saves.
    func watch() async {
        let generation = documentGeneration
        while !Task.isCancelled && generation == documentGeneration {
            do {
                try await Task.sleep(for: .seconds(pane.machine == "local" ? 1 : 2))
                guard generation == documentGeneration else { return }
                guard ready, !saving, editor?.window != nil, !NSApp.isHidden else { continue }
                let prior = revision
                let result = try await project.request("read", ["path": pane.source, "revision": prior ?? ""])
                try Task.checkCancellation()
                guard generation == documentGeneration, revision == prior, !saving else { continue }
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
                guard !Task.isCancelled, generation == documentGeneration else { return }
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

    func openFromTree(_ item: FileItem, compact: Bool) {
        guard let workspace else { return }
        if item.path == pane.source {
            if compact { workspace.setTree(false, for: pane) }
            wantsTree = false
            if let point = item.location { workspace.jumps[pane.id] = point }
            workspace.focus(pane.id)
        } else {
            closeFile(replacingWith: .file(item, compact: compact))
        }
    }

    /// Wait for the controller to persist the next path before releasing this document.
    func closeFile(replacingWith destination: Destination = .empty) {
        guard let workspace, !saving, pane.source != destination.path else { return }
        if !ready && !pane.source.isEmpty && media == nil && FileManager.default.fileExists(atPath: draftURL.path) {
            issue = "Let the saved draft finish loading before switching files."
            return
        }
        if dirty {
            let alert = NSAlert()
            alert.messageText = "Save changes to “\(pane.display)” before closing the file?"
            switch destination {
            case .empty: alert.informativeText = "The editor and project folder will stay open."
            case .folder: alert.informativeText = "The new folder will open in this panel."
            case .file(let file, _): alert.informativeText = "“\(file.name)” will open in this panel."
            }
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Changes")
            switch alert.runModal() {
            case .alertFirstButtonReturn: save(closeAfter: true, replacingWith: destination); return
            case .alertThirdButtonReturn: break
            default: return
            }
        }
        pendingNavigation = (destination, editor?.revision)
        if case .file = destination, !isSelected { workspace.focus(pane.id) }
        workspace.send(["--from", pane.id, "navigate", "--", destination.path])
    }

    func finishNavigation(_ next: Node) {
        guard let workspace, next.source != pane.source else { return }
        let pending = pendingNavigation?.destination.path == next.source ? pendingNavigation : nil
        if pending != nil { pendingNavigation = nil }
        // A stale navigation event or an edit made while the command was
        // in flight must never discard text the user didn't confirm.
        if saving || (dirty && (pending?.revision == nil || editor?.revision != pending?.revision)) {
            pendingNavigation = nil
            workspace.send(["--from", pane.id, "navigate", "--", pane.source])
            return
        }
        documentGeneration &+= 1
        let treeWasVisible = workspace.treeVisible(pane)
        dismissResults()
        diagnosticsTask?.cancel()
        tintTask?.cancel()
        draftTask?.cancel()
        editor?.resetVim()
        editor?.delegate = nil
        editor?.model = nil
        sourceScroll = nil
        previewView = nil
        dirty = false
        flush()
        ready = false
        issue = nil
        cursor = SourceLocation(line: 1, column: 0)
        text = ""
        original = ""
        baseHash = ""
        revision = nil
        symbols = []
        problems = []
        diskNotice = nil
        workspace.forgetDocument(in: pane.id)
        pane = next
        switch pending?.destination {
        case .file(let item, let compact):
            workspace.setTree(!compact, for: next)
            wantsTree = false
            if let point = item.location { workspace.jumps[next.id] = point }
        case .folder(let folder):
            workspace.replaceFolder(next, directory: folder)
            return
        case .empty, nil:
            workspace.setTree(treeWasVisible, for: next)
            wantsTree = next.source.isEmpty && treeWasVisible
        }
        workspace.focusView(next.id)
    }

    func save(closeAfter: Bool = false, replacingWith destination: Destination = .empty) {
        guard !saving, media == nil else { return }
        guard dirty else {
            if closeAfter { closeFile(replacingWith: destination) }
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
                    closeFile(replacingWith: destination)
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
        updateCursor(at: editor.selectedRange().location)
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
        updateCursor(at: editor.selectedRange().location)
    }

    func updateCursor(at offset: Int) {
        guard let editor, offset != NSNotFound else { return }
        let point = editor.location(at: offset)
        guard point != cursor else { return }
        if point.line != cursor.line, workspace?.settings.vimEnabled == true {
            editor.enclosingScrollView?.verticalRulerView?.needsDisplay = true
        }
        cursor = point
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
                    document.id(model.pane.source).frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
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
                    MediaPreview(model: model, kind: kind)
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
                    .task(id: attempt) { await model.waitForDocument() }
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
                .contextMenu {
                    if model.media != nil {
                        Button("Reload Preview") { model.previewRefresh &+= 1 }
                    } else if !node.source.isEmpty {
                        Button("Reload from Disk") { Task { await model.load(discard: true) } }.disabled(model.saving)
                    }
                }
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
                    Text(verbatim: "\(model.cursor.line):\(model.cursor.column + 1)")
                        .foregroundStyle(Ink.muted).monospacedDigit()
                }
                if width >= 375 {
                    CodeMenu(model: model)
                    ToolButton("magnifyingglass", "Find  ⌘F", size: 22) { model.find() }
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
