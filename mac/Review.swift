import SwiftUI

struct ReviewView: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    @State private var project: ProjectService
    @State private var files: [FileItem]?
    @State private var patch: Patch?
    @State private var issue: String?
    @State private var fileIssue: String?
    @State private var revision = 0
    @State private var verified = Set<String>()
    @State private var checking = false
    @State private var raw = false
    @State private var changeNotice: String?
    @State private var filter = ""
    @State private var collapsed = false
    @State private var hideWhitespace = false
    @State private var extended = false
    @State private var history = false
    private var notes: [ReviewComment] {
        guard let space = workspace.state?.spaces.first(where: { space in
            space.tabs.contains { $0.root.leaves.contains { $0.id == pane.id } }
        }) else { return [] }
        return (space.comments ?? []).filter { $0.host == pane.machine && $0.cwd == pane.directory }
    }
    @AppStorage("splitDiff") private var split = false

    private struct RenderKey: Equatable {
        let id: String
        let hideWhitespace, extended: Bool
    }

    private func renderKey(_ file: FileItem) -> RenderKey {
        RenderKey(id: file.id, hideWhitespace: !raw && hideWhitespace, extended: !raw && extended)
    }

    init(workspace: Workspace, pane: Node) {
        self.workspace = workspace
        self.pane = pane
        _project = State(initialValue: ProjectService(ProjectKey(pane)))
    }

    private var selection: String { workspace.state?.panes.first { $0.id == pane.id }?.source ?? pane.source }
    private var visibleFiles: [FileItem] {
        guard !filter.isEmpty else { return files ?? [] }
        return (files ?? []).filter { $0.path.localizedCaseInsensitiveContains(filter) }
    }
    private var current: FileItem? { visibleFiles.first { $0.id == selection } ?? visibleFiles.first }
    private var saved: [String: String] { workspace.settings.reviews?[pane.id] ?? [:] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Files changed").fontWeight(.semibold)
                if let files, !files.isEmpty {
                    Text("\(verified.count) of \(files.count) viewed").foregroundStyle(Ink.muted)
                    ProgressView(value: Double(verified.count), total: Double(files.count)).frame(maxWidth: 100)
                }
                Spacer(minLength: 0)
                if !notes.isEmpty {
                    Button { history = true } label: {
                        Label(String(notes.filter { !$0.resolved }.count), systemImage: "bubble.left.and.bubble.right")
                    }.buttonStyle(.plain).help("Review comments, including resolved and outdated lines")
                        .accessibilityLabel("Review comments")
                        .popover(isPresented: $history) {
                            CommentHistory(notes: notes, files: files ?? [], current: current, hash: patch?.hash,
                                           resolve: resolve) { file in
                                filter = ""
                                collapsed = false
                                select(file)
                            }
                        }
                }
                ViewThatFits(in: .horizontal) {
                    Picker("Diff layout", selection: $split) {
                        Text("Unified").tag(false)
                        Text("Split").tag(true)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 135).disabled(raw)
                    EmptyView()
                }
                Menu {
                    Picker("Layout", selection: $split) {
                        Text("Unified").tag(false)
                        Text("Split").tag(true)
                    }.pickerStyle(.inline)
                    Divider()
                    Toggle("Hide whitespace changes", isOn: $hideWhitespace).disabled(raw)
                    Toggle("Show 30 lines of context", isOn: $extended).disabled(raw)
                    Toggle("Original patch", isOn: $raw)
                } label: { Image(systemName: "gearshape") }
                    .menuStyle(.borderlessButton).fixedSize().help("Diff settings").accessibilityLabel("Diff settings")
                ToolButton("arrow.clockwise", "Refresh Changes") { revision += 1 }
            }.padding(.horizontal, 12).frame(height: 39).background(Ink.chrome)
            Divider()
            if let files {
                if files.isEmpty {
                    ContentUnavailableView("No changes", systemImage: "checkmark.circle",
                                           description: Text("The working tree and index are clean."))
                } else {
                    GeometryReader { size in
                        HStack(spacing: 0) {
                            if size.size.width >= 675 {
                                VStack(spacing: 6) {
                                    TextField("Filter changed files", text: $filter)
                                        .textFieldStyle(.roundedBorder).padding(.horizontal, 10).padding(.top, 10)
                                    fileList(visibleFiles)
                                }.frame(width: min(285, size.size.width * 0.26))
                                Divider()
                            }
                            if let current {
                                detail(current, compact: size.size.width < 675)
                                    .padding(12)
                                    .task(id: renderKey(current)) { await load(current) }
                                    .onChange(of: current.id) { collapsed = false }
                            } else {
                                ContentUnavailableView {
                                    Label("No matching files", systemImage: "magnifyingglass")
                                } actions: { Button("Clear Filter") { filter = "" } }
                            }
                        }
                    }
                }
            } else {
                ProjectNotice(error: issue, loading: "Loading changes from \(project.key.label)…") { revision += 1 }
            }
        }.background(Ink.base).foregroundStyle(Ink.text).font(.system(size: 12))
            .onChange(of: patch?.hash, initial: true) {
                workspace.mobile.reviewText[pane.id] = patch.map { MobileSharing.excerpt($0.raw) }
            }
            .onDisappear { workspace.mobile.reviewText[pane.id] = nil }
            .onChange(of: selection) {
                if !visibleFiles.contains(where: { $0.id == selection }) { filter = "" }
            }
            .onChange(of: workspace.reviewRefresh) {
                if workspace.state?.pane.id == pane.id { revision += 1 }
            }
            .task(id: revision) { await refresh() }
    }

    private func fileList(_ files: [FileItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(FileItem.layers, id: \.self) { layer in
                        let group = files.filter { $0.layer == layer }
                        if !group.isEmpty {
                            Text("\(layer)   \(group.count)").fontWeight(.semibold).padding(8)
                            ForEach(group) { file in
                                Button { select(file) } label: {
                                    HStack(spacing: 6) {
                                        Text(file.code ?? "").font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(file.tint).frame(width: 14)
                                        Text(file.path).lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 0)
                                        if notes.contains(where: { !$0.resolved && $0.matches(file) }) {
                                            Image(systemName: "bubble.left").foregroundStyle(Ink.accent)
                                        }
                                        if verified.contains(file.id) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Ink.green) }
                                    }.padding(.horizontal, 7).frame(height: 28)
                                        .background(file.id == current?.id ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(file.id).help(file.path)
                            }
                        }
                    }
                }.padding(7)
            }.onChange(of: current?.id, initial: true) { if let current { proxy.scrollTo(current.id) } }
        }.background(Ink.chrome.opacity(0.45))
    }

    private func detail(_ file: FileItem, compact: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if compact {
                    Menu {
                        ForEach(files ?? []) { item in
                            Button("\(item.layer ?? "") · \(item.path)") { select(item) }
                        }
                    } label: { Image(systemName: "list.bullet") }.fixedSize()
                }
                ToolButton(collapsed ? "chevron.right" : "chevron.down", collapsed ? "Expand file" : "Collapse file", size: 20) { collapsed.toggle() }
                Text(file.old.map { $0 + " → " + file.path } ?? file.path).font(.system(size: 12, weight: .semibold, design: .monospaced)).truncationMode(.middle).lineLimit(1).help(file.path)
                Spacer(minLength: 0)
                if let patch {
                    if !compact { summary(patch) }
                    Toggle("Viewed", isOn: Binding(get: { verified.contains(file.id) }, set: { value in
                        Task { await mark(file, hash: patch.hash, viewed: value) }
                    })).disabled(checking || (!raw && hideWhitespace && !verified.contains(file.id)))
                }
                ToolButton("chevron.up", "Previous Change") { step(-1) }
                ToolButton("chevron.down", "Next Change") { step(1) }
            }.padding(.horizontal, 10).frame(height: 40).background(Ink.chrome.opacity(0.5))
            if !raw && hideWhitespace {
                HStack {
                    Text("Whitespace changes hidden").foregroundStyle(Ink.muted)
                    Button("Show all to review") { hideWhitespace = false }.buttonStyle(.link)
                }.padding(7)
            }
            if let changeNotice { Text(changeNotice).foregroundStyle(Ink.amber).padding(6) }
            if collapsed {
                Spacer(minLength: 0)
            } else if let patch {
                if patch.raw.isEmpty {
                    ContentUnavailableView("No visible changes", systemImage: "line.3.horizontal.decrease.circle")
                } else if raw {
                    ScrollView([.horizontal, .vertical]) {
                        Text(patch.raw).textSelection(.enabled)
                            .font(.system(size: 12, design: .monospaced)).padding(12)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    let comments = notes.filter { $0.matches(file) && !$0.resolved }
                    if comments.contains(where: { $0.hash != patch.hash }) {
                        Button("View comments on a previous version") { history = true }
                            .buttonStyle(.link).padding(7)
                    }
                    PatchView(patch: patch, path: file.path, split: split, extended: $extended,
                              notes: Dictionary(grouping: comments.filter { $0.hash == patch.hash }, by: \.point),
                              resolve: resolve) { point, text in
                        let latest = try await fetch(file, digestOnly: true)
                        guard latest.hash == patch.hash else {
                            throw ProjectError("The patch changed. Copy your comment and refresh before commenting on a new line.")
                        }
                        workspace.send(["--from", pane.id, "comment", file.layer ?? "", file.path, patch.hash,
                                        point.side, String(point.line), text])
                    }
                        .id(file.id + patch.hash)
                }
            } else {
                ProjectNotice(error: fileIssue, loading: "Reading \(file.name) on \(project.key.label)…") { revision += 1 }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Ink.border))
    }

    private func summary(_ patch: Patch) -> some View {
        let total = patch.additions + patch.deletions
        let blocks = min(total, 5)
        let green = total > 0 ? Int((Double(blocks * patch.additions) / Double(total)).rounded()) : 0
        return HStack(spacing: 5) {
            Text("+\(patch.additions)").foregroundStyle(Ink.green)
            Text("−\(patch.deletions)").foregroundStyle(Color(hex: 0xE65554))
            HStack(spacing: 1) {
                ForEach(0..<5, id: \.self) { i in
                    Rectangle().fill(i >= blocks ? Ink.border : i < green ? Ink.green : Color(hex: 0xE65554))
                        .frame(width: 8, height: 8)
                }
            }
        }.fontWeight(.semibold)
    }

    private func resolve(_ note: ReviewComment) {
        workspace.send(["--from", pane.id, "resolve", note.id] + (note.resolved ? ["--reopen"] : []))
    }

    private func select(_ file: FileItem) {
        workspace.send(["--from", pane.id, "navigate", file.id])
    }

    private func step(_ amount: Int) {
        let files = visibleFiles
        guard let i = files.firstIndex(where: { $0.id == current?.id }) else { return }
        select(files[(i + amount + files.count) % files.count])
    }

    private func fetch(_ file: FileItem, digestOnly: Bool = false) async throws -> ProjectReply {
        let mode = renderKey(file)
        return try await project.request("patch", ["path": file.path, "layer": file.layer ?? "",
            "context": mode.extended ? "30" : "3", "whitespace": mode.hideWhitespace ? "hide" : "show",
            "digest": digestOnly ? "only" : "full"])
    }

    private func refresh() async {
        issue = nil
        files = nil
        verified.removeAll()
        patch = nil
        do {
            let result = try await project.request("changes")
            try Task.checkCancellation()
            let items = (result.items ?? []).sorted { a, b in
                let layers = FileItem.layers
                return (layers.firstIndex(of: a.layer ?? "") ?? 0, a.path) < (layers.firstIndex(of: b.layer ?? "") ?? 0, b.path)
            }
            files = items
            for item in items where saved[item.id] != nil && item.id != current?.id {
                try Task.checkCancellation()
                let latest = try? await fetch(item, digestOnly: true)
                try Task.checkCancellation()
                if let hash = latest?.hash, hash == saved[item.id] { verified.insert(item.id) }
            }
        } catch { if !Task.isCancelled { self.issue = error.localizedDescription } }
    }

    private func load(_ file: FileItem) async {
        fileIssue = nil
        patch = nil
        changeNotice = nil
        do {
            let reply = try await fetch(file)
            try Task.checkCancellation()
            let parsed = await Task.detached { Patch(reply.text ?? "", hash: reply.hash ?? "") }.value
            guard !Task.isCancelled, current?.id == file.id else { return }
            patch = parsed
            if saved[file.id] == parsed.hash { verified.insert(file.id) }
            else { verified.remove(file.id) }
        } catch { if !Task.isCancelled { fileIssue = error.localizedDescription } }
    }

    private func mark(_ file: FileItem, hash: String, viewed: Bool) async {
        checking = true
        defer { checking = false }
        if viewed {
            do {
                let latest = try await fetch(file, digestOnly: true)
                guard latest.hash == hash else {
                    if current?.id == file.id {
                        await load(file)
                        changeNotice = "This change was updated. Review the new patch before marking it viewed."
                    }
                    return
                }
                verified.insert(file.id)
            } catch { changeNotice = error.localizedDescription; return }
        } else { verified.remove(file.id) }
        if current?.id == file.id { changeNotice = nil }
        var reviews = workspace.settings.reviews ?? [:]
        reviews[pane.id, default: [:]][file.id] = viewed ? hash : nil
        workspace.settings.reviews = reviews
    }
}

extension FileItem {
    static let layers = ["Conflicts", "Staged", "Unstaged", "New"]
    @MainActor var tint: Color {
        switch code {
        case "A": Ink.green
        case "D", "U": Color(hex: 0xF47D7B)
        case "R": Ink.amber
        default: Ink.accent
        }
    }
}
