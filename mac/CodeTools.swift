import SwiftUI

struct ProjectFolder: Hashable {
    let host, directory: String
    init(_ node: Node) { host = node.machine; directory = node.directory }
}

struct LanguageKey: Hashable {
    let folder: ProjectFolder
    let family: String

    init(_ node: Node) {
        folder = ProjectFolder(node)
        let ext = (node.source as NSString).pathExtension.lowercased()
        switch ext {
        case "h", "c", "cc", "cpp", "hpp": family = "clangd"
        case "js", "ts", "jsx", "tsx": family = "typescript"
        default: family = ext
        }
    }
}

extension Workspace {
    func languageWorker(for pane: Node) -> ProjectService {
        let key = LanguageKey(pane)
        if let worker = languageWorkers[key] { return worker }
        let worker = ProjectService(ProjectKey(pane), language: true)
        languageWorkers[key] = worker
        return worker
    }

    func retireLanguageWorkers(keeping ids: Set<String>) {
        for item in editors.values where !ids.contains(item.pane.id) {
            item.lookup?.cancel()
            item.diagnosticsTask?.cancel()
            let key = LanguageKey(item.pane)
            guard let worker = languageWorkers[key] else { continue }
            if !ids.contains(worker.key.pane) {
                languageWorkers[key] = nil
            } else {
                let path = item.pane.source
                Task { _ = try? await worker.request("close", ["path": path]) }
            }
        }
    }
}

enum CodeAction: String, CaseIterable {
    case definition, references, completion, hover, diagnostics
    var title: String {
        switch self {
        case .definition: "Go to Declaration"
        case .references: "Find Usages"
        case .completion: "Code Completion"
        case .hover: "Quick Documentation"
        case .diagnostics: "Check for Problems"
        }
    }
    var shortcut: String {
        switch self {
        case .definition: "⌘B"
        case .references: "⌥F7"
        case .completion: "⌃Space"
        case .hover: "⌃J"
        case .diagnostics: ""
        }
    }
}

struct CodeResults {
    var action: CodeAction?
    var waiting = false
    var confirm = false
    var message = ""
    var items = [FileItem]()
    var index = 0
    var caret = 0
}

extension EditorModel {
    func dismissResults() {
        lookup?.cancel()
        lookup = nil
        if tools.action != nil { tools = CodeResults() }
    }

    func scheduleDiagnostics() {
        diagnosticsTask?.cancel()
        if !problems.isEmpty {
            problems = []
            editor?.markProblems([])
        }
        guard let workspace, workspace.trustedProjects.contains(ProjectFolder(pane)),
              !pane.source.isEmpty, text.utf8.count <= 512 * 1024 else { return }
        let snapshot = text
        diagnosticsTask = Task { [weak self, weak workspace] in
            do {
                try await Task.sleep(for: .milliseconds(550))
                guard let self, let workspace, editor?.window != nil, snapshot == text else { return }
                let result = try await workspace.languageWorker(for: pane).request("diagnostics",
                    ["path": pane.source, "text": snapshot, "line": "0", "column": "0"])
                guard !Task.isCancelled, snapshot == text else { return }
                displayDiagnostics(result.items ?? [])
            } catch {
                // The explicit Check for Problems action surfaces connection
                // and server errors. Avoid a popup on every edit.
            }
        }
    }

    private func displayDiagnostics(_ items: [FileItem]) {
        problems = items.filter { ($0.severity ?? 1) <= 2 }
        editor?.markProblems(problems)
    }

    func run(_ action: CodeAction, enable: Bool = false) {
        guard let workspace, let editor else { return }
        dismissResults()
        let key = LanguageKey(pane)
        if enable {
            workspace.trustedProjects.insert(key.folder)
            for model in workspace.editors.values where ProjectFolder(model.pane) == key.folder {
                if model !== self || action != .diagnostics { model.scheduleDiagnostics() }
            }
        }
        guard workspace.trustedProjects.contains(key.folder) else {
            tools = CodeResults(action: action, confirm: true)
            return
        }

        let source = text as NSString
        let caret = editor.selectedRange().location
        guard caret <= source.length else { return }
        let prefix = source.substring(to: caret)
        let line = prefix.utf8.filter { $0 == 10 }.count
        let column = caret - source.lineRange(for: NSRange(location: caret, length: 0)).location
        let request = ["path": pane.source, "text": text, "line": String(line), "column": String(column)]
        let service = workspace.languageWorker(for: pane)
        let siblings = workspace.editors.values.filter {
            $0 !== self && $0.ready && LanguageKey($0.pane) == key
        }.map { ["path": $0.pane.source, "text": $0.text] }

        tools = CodeResults(action: action, waiting: true, caret: caret)
        lookup = Task { [weak self] in
            do {
                for snapshot in siblings { _ = try await service.request("sync", snapshot) }
                let result = try await service.request(action.rawValue, request)
                guard let self, !Task.isCancelled else { return }
                tools.waiting = false
                tools.items = result.items ?? []
                if action == .diagnostics { displayDiagnostics(tools.items) }
                if action == .definition, tools.items.count == 1 {
                    pickResult(0)
                } else if tools.items.isEmpty {
                    if let text = result.text, !text.isEmpty {
                        tools.message = text
                    } else {
                        tools.message = action == .diagnostics ? "No problems reported for this file." : "No results here. Try a project symbol."
                    }
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                tools.waiting = false
                tools.message = project.key.label + " · " + error.localizedDescription
            }
        }
    }

    func stepResult(_ delta: Int) {
        let count = tools.items.count
        guard count > 0 else { return }
        tools.index = (tools.index + delta + count) % count
    }

    func pickResult(_ index: Int) {
        guard let editor, tools.items.indices.contains(index) else { return }
        let item = tools.items[index]
        let caret = tools.caret
        dismissResults()
        if let insert = item.insert, let start = item.column, let end = item.end {
            guard editor.selectedRange().location == caret, start >= 0, end >= start else { return }
            let line = (text as NSString).lineRange(for: NSRange(location: caret, length: 0))
            guard end <= line.length else { return }
            editor.breakUndoCoalescing()
            editor.insertText(insert, replacementRange: NSRange(location: line.location + start, length: end - start))
            editor.breakUndoCoalescing()
            editor.window?.makeFirstResponder(editor)
        } else if let point = item.location, item.path == pane.source {
            editor.jump(line: point.line, column: point.column)
        } else {
            workspace?.openFile(project.key, item, builtIn: true)
        }
    }
}

struct CodeMenu: View {
    @ObservedObject var model: EditorModel
    var body: some View {
        Menu {
            ForEach(CodeAction.allCases, id: \.self) { action in
                Button(action.title + "     " + action.shortcut) { model.run(action) }
            }
        } label: { Image(systemName: "chevron.left.forwardslash.chevron.right") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("Code Intelligence")
            .help("Code Intelligence · Declaration  ⌘B · Usages  ⌥F7 · Completion  ⌃Space")
    }
}

struct CodePanel: View {
    @ObservedObject var model: EditorModel
    private var result: CodeResults { model.tools }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(result.action?.title ?? "").fontWeight(.semibold).lineLimit(1)
                if !result.items.isEmpty {
                    Text("\(result.items.count)    ↑ ↓  Select    ↩  Open").foregroundStyle(Ink.muted)
                }
                Spacer()
                if result.waiting { ProgressView().controlSize(.mini) }
                ToolButton("xmark", "Close Results  Esc", size: 20) { model.dismissResults() }
            }
            if result.confirm, let action = result.action {
                Text("Enable language tools for \(model.project.key.name) on \(model.project.key.label)? Language servers can run project code. Enable only for a project you trust.")
                    .fixedSize(horizontal: false, vertical: true).help(model.pane.directory)
                Button("Enable Until Quit") { model.run(action, enable: true) }
            } else if result.waiting {
                Text("Checking the project on \(model.project.key.label)…").foregroundStyle(Ink.muted)
            } else if !result.message.isEmpty {
                ScrollView {
                    Text(result.message).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(135, 35 + CGFloat(result.message.filter { $0 == "\n" }.count) * 15))
            } else {
                list
            }
        }.padding(10).background(Ink.chrome).overlay(alignment: .top) { Ink.border.frame(height: 1) }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(result.items.enumerated()), id: \.offset) { index, item in
                        Button { model.pickResult(index) } label: {
                            HStack {
                                if item.severity != nil { Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.amber) }
                                Text(item.path + (item.line.map { ":\($0)" } ?? ""))
                                    .font(.system(size: 12, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                                if let detail = item.snippet { Text(detail).lineLimit(1).foregroundStyle(Ink.muted) }
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 6).frame(height: 26)
                                .background(index == result.index ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(index).help(item.snippet ?? item.path)
                    }
                }
            }.frame(height: CGFloat(min(6, result.items.count)) * 26)
                .onChange(of: result.index) { proxy.scrollTo(result.index) }
        }
    }
}
