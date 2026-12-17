import SwiftUI

struct ProjectKey: Hashable, Sendable {
    let pane, host, directory: String
    init(_ node: Node, directory: String? = nil) {
        pane = node.id
        host = node.machine
        self.directory = directory ?? node.directory
    }
    var label: String { host == "local" ? "Local" : host }
    var name: String { (directory as NSString).lastPathComponent }
}

struct FileItem: Decodable, Identifiable, Equatable, Sendable {
    let path: String
    var line, column, end, severity: Int?
    var insert: String?
    var location: SourceLocation? { line.map { SourceLocation(line: $0, column: column ?? 0) } }
    var folder: Bool?
    var snippet, layer, code, old: String?
    var id: String { "\(layer ?? ""):\(line ?? 0):\(path)" }
    var name: String { (path as NSString).lastPathComponent }
    var symbol: String {
        if folder == true { return "folder" }
        if let kind = MediaKind(path) { return kind.symbol }
        switch (path as NSString).pathExtension.lowercased() {
        case "md", "txt": return "doc.text"
        case "toml", "json", "yml", "yaml": return "slider.horizontal.3"
        default: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

struct ProjectReply: Decodable, Sendable {
    struct Listing: Decodable, Sendable {
        let revision: String?
        let items: [FileItem]?
    }
    var error, text, hash, repo, revision: String?
    var mediaPath, chunk: String?
    var size: Int?
    var folders: [String: Listing]?
    var agents: [String]?
    var items: [FileItem]?
    var partial: Bool?
    var retryAfterMs: Int?
    var outsideRepository: Bool?
}

struct ProjectError: LocalizedError {
    let errorDescription: String?
    let outsideRepository: Bool
    init(_ reason: String, outsideRepository: Bool = false) {
        errorDescription = reason
        self.outsideRepository = outsideRepository
    }
}

/// Serial requests share a single process. Blocking pipe IO stays off the
/// main thread and Swift's cooperative executor. EOF retires the worker.
final class ProjectService: @unchecked Sendable {
    let key: ProjectKey
    private let workerName: String
    private let queue = DispatchQueue(label: "dev.yam.project", qos: .userInitiated)
    private var worker: Process?
    private var stdin: FileHandle?
    private var stdout: FileHandle?

    init(_ key: ProjectKey, language: Bool = false) {
        self.key = key
        workerName = language ? "language" : "project"
    }
    deinit { try? stdin?.close() }

    private func connect() throws {
        if worker?.isRunning == true { return }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = Paths.executable
        process.arguments = [workerName, key.pane, key.directory, key.host]
        process.standardInput = input
        process.standardOutput = output
        // Structured errors reach the editor through stdout. Keep raw SSH
        // diagnostics and worker tracebacks out of the Mac's console.
        process.standardError = FileHandle.nullDevice
        try process.run()
        worker = process
        stdin = input.fileHandleForWriting
        stdout = output.fileHandleForReading
    }

    private func exchange(_ request: [String: String]) throws -> ProjectReply {
        try connect()
        do {
            let data = try JSONEncoder().encode(request)
            try stdin?.write(contentsOf: data + Data([10]))
            var response = Data()
            while let chunk = stdout?.availableData, !chunk.isEmpty {
                response.append(chunk)
                if response.count > 32 * 1024 * 1024 { throw ProjectError("Response too large. Narrow the search.") }
                if response.last == 10 {
                    return try JSONDecoder().decode(ProjectReply.self, from: response)
                }
            }
            throw ProjectError("Lost the project connection to \(key.label). Check the host and Python 3, then retry.")
        } catch {
            try? stdin?.close()
            worker = nil
            stdout = nil
            throw error
        }
    }

    func request(_ op: String, _ arguments: [String: String] = [:]) async throws -> ProjectReply {
        try Task.checkCancellation()
        let result: ProjectReply = try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result {
                    try exchange(arguments.merging(["op": op]) { _, new in new })
                })
            }
        }
        if let error = result.error { throw ProjectError(error, outsideRepository: result.outsideRepository == true) }
        return result
    }
}

struct ProjectNotice: View {
    let error: String?
    let loading: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            if let error {
                Image(systemName: "exclamationmark.circle").foregroundStyle(Ink.amber)
                Text(error).textSelection(.enabled)
                Button("Try Again", action: retry)
            } else {
                ProgressView().controlSize(.small)
                Text(loading)
            }
        }.font(.callout).foregroundStyle(Ink.muted).multilineTextAlignment(.center)
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct EditorPreference: Codable, Equatable {
    var custom = false
    var program = "nvim"
    var arguments = "."
    var valid: Bool { !custom || !program.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func launch(_ path: String?) throws -> String {
        guard valid else { throw ProjectError("Choose an executable in Settings first.") }
        var spec = ["program": program, "arguments": arguments]
        if let path { spec["file"] = "./" + path }
        return String(decoding: try JSONEncoder().encode(spec), as: UTF8.self)
    }
}

extension Workspace {
    func treeVisible(_ pane: Node) -> Bool {
        settings.fileTrees?[pane.id] ?? pane.source.isEmpty
    }

    func setTree(_ visible: Bool, for pane: Node) {
        editors[pane.id]?.wantsTree = visible
        editors[pane.id]?.treeKeys.removeAll()
        guard settings.fileTrees?[pane.id] != visible else { return }
        var trees = settings.fileTrees ?? [:]
        trees[pane.id] = visible
        settings.fileTrees = trees
    }

    func focusTree(_ pane: Node) {
        setTree(true, for: pane)
        focus(pane.id)
    }

    func toggleTreeFocus(_ pane: Node) {
        guard let model = editors[pane.id] else { return }
        if let tree = model.tree, tree.window?.firstResponder === tree {
            if pane.source.isEmpty { return }
            if model.editor?.window == nil && model.previewView?.window == nil { setTree(false, for: pane) }
            model.wantsTree = false
        } else { setTree(true, for: pane) }
        focusView(pane.id)
    }

    func toggleFiles(for target: Node? = nil) {
        guard let pane = target ?? state?.pane else { return }
        let folder = (target == nil ? state?.project.directory : nil) ?? pane.directory
        if pane.type == "editor", pane.directory == folder {
            setTree(!treeVisible(pane), for: pane)
            focus(pane.id)
            return
        }
        if let editor = state?.space.tabs.flatMap({ $0.root.leaves }).first(where: {
            $0.type == "editor" && $0.machine == pane.machine && $0.directory == folder
        }) {
            setTree(true, for: editor)
            focus(editor.id)
        } else {
            send(["--from", pane.id, pane.type == "selector" ? "choose" : "tab", "editor", "--value", "", "--cwd", folder])
        }
    }

    enum FolderUse { case panel, space, review }

    func openFolder(_ key: ProjectKey, directory: String? = nil, for purpose: FolderUse = .panel) {
        let explanation: String? = switch purpose {
        case .panel: nil
        case .space: "New panels in this space on \(key.label) will start here. Running sessions stay where they are."
        case .review: "This folder isn’t part of a Git repository. Choose a project to view changes."
        }
        var target = directory
        if target == nil && key.host == "local" {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = purpose == .space ? "Set Folder" : purpose == .review ? "Open Changes" : "Open Folder"
            if let explanation { panel.message = explanation }
            panel.directoryURL = URL(fileURLWithPath: (key.directory as NSString).expandingTildeInPath)
            guard panel.runModal() == .OK else { return }
            target = panel.url?.path
        } else if target == nil {
            let alert = NSAlert()
            alert.messageText = "Open Folder on \(key.host)"
            if let explanation { alert.informativeText = explanation }
            let path = NSTextField(string: key.directory)
            path.frame.size = NSSize(width: 340, height: 24)
            alert.accessoryView = path
            alert.window.initialFirstResponder = path
            alert.addButton(withTitle: "Open Folder")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
            target = path.stringValue
        }
        guard let target, target.hasPrefix("/") || target == "~" || target.hasPrefix("~/") else {
            error = "Enter a full path or a path beginning with ~/."
            return
        }
        guard let pane = state?.panes.first(where: { $0.id == key.pane }), pane.machine == key.host else { return }
        if purpose == .space {
            send(["--from", key.pane, "space-cwd", target])
        } else if purpose == .review {
            send(["--from", key.pane, pane.type == "selector" ? "choose" : "tab", "review", "--cwd", target])
        } else if pane.type == "editor" {
            guard let model = editor(for: pane), model.pane.directory == key.directory else { return }
            if pane.directory == target {
                focusTree(pane)
            } else if pane.source.isEmpty {
                replaceFolder(pane, directory: target)
            } else {
                model.closeFile(replacingWith: .folder(target))
            }
        } else if pane.type == "selector" {
            send(["--from", key.pane, "cwd", target])
        } else {
            send(["--from", key.pane, "tab", "editor", "--cwd", target])
        }
    }

    func replaceFolder(_ pane: Node, directory: String) {
        guard pane.type == "editor", pane.source.isEmpty else { return }
        send(["--from", pane.id, "choose", "editor", "--value", "", "--cwd", directory])
    }

    func openFile(_ key: ProjectKey, _ item: FileItem? = nil, builtIn: Bool = false, compact: Bool = false,
                  newTab: Bool = false) {
        let prefs = settings.editor ?? EditorPreference()
        let path = item?.path ?? ""
        let title = item?.name ?? (prefs.program as NSString).lastPathComponent
        if prefs.custom && !builtIn {
            do {
                let spec = try prefs.launch(item?.path)
                send(["--from", key.pane, "tab", "tool", "--value", spec, "--name", title, "--cwd", key.directory])
            } catch { self.error = error.localizedDescription }
            return
        }
        if let existing = state?.space.tabs.flatMap({ $0.root.leaves }).first(where: {
            $0.type == "editor" && $0.machine == key.host && $0.directory == key.directory && $0.source == path
        }) {
            if let point = item?.location { jumps[existing.id] = point }
            if compact { setTree(false, for: existing) }
            focus(existing.id)
            return
        }
        if let point = item?.location { pendingJump = (key.host, key.directory, path, point) }
        let origin = state?.panes.first { $0.id == key.pane }
        if !compact, let origin, origin.type == "editor", treeVisible(origin) {
            showTreeForFile = (key.host, key.directory, path)
        }
        let fill = !newTab && origin?.type == "editor" && origin?.source.isEmpty == true && !path.isEmpty
        send(["--from", key.pane, fill ? "choose" : "tab", "editor", "--value", path, "--cwd", key.directory])
    }

    func openReview(from source: Node? = nil) {
        guard let pane = source ?? state?.pane else { return }
        let key = ProjectKey(pane, directory: source == nil ? state?.project.directory : nil)
        if pane.type == "review" && key.directory == pane.directory {
            reviewRefresh += 1
            return
        }
        if pane.id != state?.pane.id { focus(pane.id) }
        guard openingReview != key else { return }
        openingReview = key
        Task {
            defer { if openingReview == key { openingReview = nil } }
            do {
                let reply = try await ProjectService(key).request("root")
                guard openingReview == key, state?.tab.root.leaves.contains(where: { $0.id == key.pane && $0.machine == key.host }) == true,
                      let directory = reply.repo else { return }
                send(["--from", key.pane, pane.type == "selector" ? "choose" : "tab", "review", "--cwd", directory])
            } catch {
                guard openingReview == key, state?.tab.root.leaves.contains(where: { $0.id == key.pane && $0.machine == key.host }) == true else { return }
                if (error as? ProjectError)?.outsideRepository == true {
                    openingReview = nil
                    openFolder(key, for: .review)
                } else { self.error = error.localizedDescription }
            }
        }
    }
}
