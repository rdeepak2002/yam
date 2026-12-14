import SwiftUI

enum SearchMode: String, Identifiable {
    case file = "Go to File", text = "Find in Files"
    var id: Self { self }
    var action: String { self == .file ? "search" : "find" }
}

struct ProjectSearch: View {
    @ObservedObject var workspace: Workspace
    let mode: SearchMode
    @State private var service: ProjectService
    @State private var query = ""
    @State private var results = [FileItem]()
    @State private var partial = false
    @State private var index = 0
    @State private var searching = false
    @State private var issue: String?
    @FocusState private var focus: Bool

    init(workspace: Workspace, key: ProjectKey, mode: SearchMode) {
        self.workspace = workspace
        self.mode = mode
        _service = State(initialValue: ProjectService(key))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(mode.rawValue).fontWeight(.semibold)
                Spacer()
                Label(service.key.name + "  ·  " + service.key.label, systemImage: "folder")
                    .foregroundStyle(Ink.muted).lineLimit(1)
                ToolButton("xmark", "Close Search") { workspace.projectSearch = nil }
            }.padding(.horizontal, 16).frame(height: 42)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.muted)
                TextField(mode == .file ? "File name or path" : "Text to find", text: $query)
                    .focused($focus).textFieldStyle(.plain).font(.system(size: 15))
                    .onSubmit { if results.indices.contains(index) { open(results[index]) } }
                    .onKeyPress(.downArrow) { move(1) }
                    .onKeyPress(.upArrow) { move(-1) }
                if searching { ProgressView().controlSize(.small) }
            }.padding(11).background(Ink.base, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.blue, lineWidth: 1.5)).padding(.horizontal, 12)
            if results.isEmpty {
                Text(issue ?? (query.isEmpty ? "Search this project on \(service.key.label)" : searching ? "Searching \(service.key.label)…" : "No matches"))
                    .foregroundStyle(Ink.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { offset, item in
                                Button { open(item) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.symbol).frame(width: 16).foregroundStyle(Ink.accent)
                                        Text(item.snippet ?? item.name).font(.system(size: 13, design: mode == .file ? .default : .monospaced))
                                            .lineLimit(1).truncationMode(.middle)
                                        Spacer(minLength: 4)
                                        Text(item.path + (item.line.map { ":\($0)" } ?? ""))
                                            .foregroundStyle(Ink.muted).font(.callout).lineLimit(1).truncationMode(.middle)
                                    }.padding(.horizontal, 9).frame(height: 31)
                                        .background(index == offset ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(offset)
                            }
                        }.padding(10)
                    }.onChange(of: index) { proxy.scrollTo(index) }
                }
            }
            Divider()
            HStack {
                Text(partial ? "Partial results · Refine your search" : results.count == 1 ? "1 result" : "\(results.count) results")
                Spacer()
                Text("↑ ↓  Select     ↩  Open     Esc  Close")
            }.font(.system(size: 11)).foregroundStyle(Ink.muted).padding(12)
        }.frame(width: 660, height: 425).background(Ink.chrome).foregroundStyle(Ink.text)
            .onAppear { focus = true }
            .onExitCommand { workspace.projectSearch = nil }
            .task(id: query) { await find() }
    }

    private func find() async {
        issue = nil
        results = []
        index = 0
        partial = false
        searching = !query.isEmpty
        guard searching else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            let reply = try await service.request(mode.action, ["query": query])
            try Task.checkCancellation()
            results = reply.items ?? []
            partial = reply.partial ?? false
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        if !Task.isCancelled { searching = false }
    }

    private func move(_ step: Int) -> KeyPress.Result {
        if !results.isEmpty { index = (index + step + results.count) % results.count }
        return .handled
    }

    private func open(_ item: FileItem) {
        workspace.projectSearch = nil
        workspace.openFile(service.key, item)
    }
}
