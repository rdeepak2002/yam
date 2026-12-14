import SwiftUI

struct ReviewView: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    @State private var project: ProjectService
    @State private var files: [FileItem]?
    @State private var repo = ""
    @State private var patch: Patch?
    @State private var issue: String?
    @State private var fileIssue: String?
    @State private var revision = 0
    @State private var verified = Set<String>()
    @State private var checking = false
    @State private var raw = false
    @State private var changeNotice: String?

    init(workspace: Workspace, pane: Node) {
        self.workspace = workspace
        self.pane = pane
        _project = State(initialValue: ProjectService(ProjectKey(pane)))
    }

    private var selection: String { workspace.reviewSelections[pane.id] ?? pane.source }
    private var current: FileItem? { files?.first { $0.id == selection } ?? files?.first }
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
                Text(repo).lineLimit(1).truncationMode(.head).foregroundStyle(Ink.muted)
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
                                fileList(files).frame(width: min(310, size.size.width * 0.29))
                                Divider()
                            }
                            if let current {
                                detail(current, compact: size.size.width < 675)
                                    .task(id: current.id) { await load(current) }
                            }
                        }
                    }
                }
            } else {
                ProjectNotice(error: issue, loading: "Loading changes from \(project.key.label)…") { revision += 1 }
            }
        }.background(Ink.base).foregroundStyle(Ink.text).font(.system(size: 12))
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
                if !compact { Text(file.layer ?? "").foregroundStyle(Ink.muted) }
                Text(file.path).fontWeight(.semibold).truncationMode(.middle).lineLimit(1).help(file.path)
                Spacer(minLength: 0)
                if let patch {
                    if !compact { Text("+\(patch.additions)").foregroundStyle(Ink.green)
                        Text("−\(patch.deletions)").foregroundStyle(Ink.removed) }
                    ToolButton("doc.plaintext", "Show Original Patch", selected: raw) { raw.toggle() }
                    Toggle("Viewed", isOn: Binding(get: { verified.contains(file.id) }, set: { value in
                        Task { await mark(file, hash: patch.hash, viewed: value) }
                    })).disabled(checking)
                }
                ToolButton("chevron.up", "Previous Change") { step(-1) }
                ToolButton("chevron.down", "Next Change") { step(1) }
            }.padding(.horizontal, 10).frame(height: 40).background(Ink.chrome.opacity(0.5))
            if let changeNotice { Text(changeNotice).foregroundStyle(Ink.amber).padding(6) }
            if let patch {
                if raw {
                    ScrollView([.horizontal, .vertical]) {
                        Text(patch.lines.map(\.text).joined(separator: "\n")).textSelection(.enabled)
                            .font(.system(size: 12, design: .monospaced)).padding(12)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else { PatchView(patch: patch).id(file.id + patch.hash) }
            } else {
                ProjectNotice(error: fileIssue, loading: "Reading \(file.name) on \(project.key.label)…") { revision += 1 }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func select(_ file: FileItem) {
        workspace.reviewSelections[pane.id] = file.id
        workspace.send(["--from", pane.id, "navigate", file.id])
    }

    private func step(_ amount: Int) {
        guard let files, let i = files.firstIndex(where: { $0.id == current?.id }) else { return }
        select(files[(i + amount + files.count) % files.count])
    }

    private func fetch(_ file: FileItem) async throws -> ProjectReply {
        try await project.request("patch", ["path": file.path, "layer": file.layer ?? ""])
    }

    private func refresh() async {
        issue = nil
        files = nil
        verified.removeAll()
        patch = nil
        do {
            let result = try await project.request("changes")
            try Task.checkCancellation()
            repo = result.repo ?? ""
            let items = (result.items ?? []).sorted { a, b in
                let layers = FileItem.layers
                return (layers.firstIndex(of: a.layer ?? "") ?? 0, a.path) < (layers.firstIndex(of: b.layer ?? "") ?? 0, b.path)
            }
            files = items
            for item in items where saved[item.id] != nil && item.id != current?.id {
                try Task.checkCancellation()
                let latest = try? await fetch(item)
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
                let latest = try await fetch(file)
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

extension Ink {
    static var removed: Color { Color(hex: 0xF47D7B) }
}

struct PatchView: View {
    let patch: Patch
    var body: some View {
        GeometryReader { size in
            ScrollView([.horizontal, .vertical]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(patch.lines) { line in
                        HStack(spacing: 0) {
                            Text(line.old.map(String.init) ?? "").frame(width: 47, alignment: .trailing)
                            Text(line.new.map(String.init) ?? "").frame(width: 47, alignment: .trailing)
                            Text(line.text).textSelection(.enabled).fixedSize().padding(.leading, 14)
                                .foregroundStyle(line.kind == .hunk ? Ink.accent : line.kind == .header ? Ink.muted : Ink.text)
                        }.frame(minWidth: size.size.width, minHeight: 22, alignment: .leading)
                            .background(color(line.kind))
                    }
                }.foregroundStyle(Ink.muted).font(.system(size: 12, design: .monospaced))
            }
        }
    }
    private func color(_ kind: PatchLine.Kind) -> Color {
        switch kind {
        case .added: Ink.green.opacity(0.17)
        case .removed: Ink.removed.opacity(0.17)
        case .hunk: Ink.blue.opacity(0.16)
        default: .clear
        }
    }
}
