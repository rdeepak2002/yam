import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

private extension PanelKind {
    var label: String {
        switch self {
        case .shell: "Terminal"
        case .browser: "Browser"
        case .editor: "Editor"
        case .review: "Changes"
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .pi: "Pi"
        }
    }
}

struct NewPanel: View {
    let session: MobileSession
    let pane: SharedPane
    @Environment(\.dismiss) private var dismiss
    @State private var kind = PanelKind.shell
    @State private var placement = PanelPlacement.tab
    @State private var value = ""
    @State private var machine: String?

    private var targets: [String: [PanelKind]] {
        pane.destinations(in: session.panes, local: session.localKinds)
    }
    private var host: String { machine ?? pane.machine }
    private var choices: [PanelKind] {
        if session.localKinds == nil && machine == nil { return pane.panelKinds ?? [] }
        // A browser always opens locally, even from a remote terminal.
        guard var kinds = targets[host] else { return [] }
        if host != "local", targets["local"]?.contains(.browser) == true { kinds.append(.browser) }
        return kinds
    }
    private var destination: String? {
        guard session.localKinds != nil else { return nil }
        return kind == .browser ? "local" : host
    }

    var body: some View {
        NavigationStack {
            Form {
                Section(pane.space) {
                    if kind != .browser, !targets.isEmpty, targets.count > 1 || host != "local" {
                        Picker("Machine", selection: Binding(get: { host }, set: {
                            machine = $0
                            value = ""
                            if !choices.contains(kind) { kind = .shell }
                        })) {
                            Text("Local").tag("local")
                            ForEach(targets.keys.filter { $0 != "local" }.sorted(), id: \.self) {
                                Text($0).tag($0)
                            }
                            if targets[host] == nil { Text("Unavailable").tag(host) }
                        }.accessibilityIdentifier("panelMachine")
                    }
                    if choices.isEmpty {
                        Text("This machine is no longer shared. Choose another machine or reopen this sheet.")
                    } else {
                        Picker("Panel", selection: $kind) {
                            ForEach(choices, id: \.self) { item in
                                Text(item == .browser && host != "local" ? "Browser on Mac" : item.label).tag(item)
                            }
                        }
                    }
                    if kind == .browser || kind == .editor {
                        TextField(kind == .browser ? "https://example.com" : "src/main.swift", text: $value)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(kind == .browser ? .URL : .default)
                    }
                    if pane.placeholder != true {
                        Picker("Layout", selection: $placement) {
                            Text("New tab").tag(PanelPlacement.tab)
                            Text("Split right").tag(PanelPlacement.split)
                            Text("Split below").tag(PanelPlacement.down)
                        }
                    }
                }
                Button("Open " + kind.label) {
                    if session.send(.open, to: pane.id, text: value, kind: kind, placement: placement, destination: destination) { dismiss() }
                }
                .disabled(!session.connected || session.sending || session.selected != pane.id || !choices.contains(kind) ||
                          (kind == .editor && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .navigationTitle("New panel").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: kind) { value = "" }
            .onChange(of: choices) { _, available in
                if !available.contains(kind), let first = available.first { kind = first }
            }
        }.presentationDetents([.medium, .large])
    }
}

struct MobileAttachment: View {
    let session: MobileSession
    let id: String
    @State private var photo: PhotosPickerItem?
    @State private var files = false
    @State private var photos = false
    @State private var clipboard = false
    @State private var reading = false
    @State private var inserted = false

    var body: some View {
        Menu {
            Button("Paste Image", systemImage: "doc.on.clipboard") { clipboard = true }
            Button("Photo Library", systemImage: "photo") { photos = true }
            Button("Choose File", systemImage: "folder") { files = true }
        } label: {
            if reading { ProgressView() }
            else { Image(systemName: inserted ? "checkmark" : "paperclip").frame(width: 32, height: 36) }
        }.accessibilityLabel("Attach photo or file")
        .disabled(reading)
        .sheet(isPresented: $clipboard) {
            VStack(spacing: 16) {
                Text("Paste an image").font(.headline)
                Text("Copy a screenshot or photo, then paste it into this terminal. YAM inserts the file path without pressing Return.")
                    .multilineTextAlignment(.center).font(.subheadline)
                PasteButton(supportedContentTypes: [.image]) { providers in
                    clipboard = false
                    guard let provider = providers.first else { return }
                    read {
                        let bytes: Data = try await withCheckedThrowingContinuation { continuation in
                            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, error in
                                if let data { continuation.resume(returning: data) }
                                else { continuation.resume(throwing: error ?? LinkError.invalid) }
                            }
                        }
                        return (bytes, "image")
                    }
                }
                Button("Cancel") { clipboard = false }
            }.padding().presentationDetents([.medium, .large])
        }
        .photosPicker(isPresented: $photos, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            read {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw LinkError.invalid }
                return (data, "image")
            }
            photo = nil
        }
        .fileImporter(isPresented: $files, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            read {
                try await Task.detached {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let info = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isRegularFileKey])
                    guard info.isRegularFile == true, let size = info.fileSize,
                          (1...MobileFile.limit).contains(size) else { throw LinkError.invalid }
                    let suffix = url.pathExtension.lowercased()
                    let ext = info.contentType?.conforms(to: .image) == true ? "image" : suffix.isEmpty ? "bin" : suffix
                    return (try Data(contentsOf: url), ext)
                }.value
            }
        }
    }

    private func read(_ operation: @escaping @MainActor () async throws -> (Data, String)) {
        reading = true
        inserted = false
        Task {
            defer { reading = false }
            do {
                let (data, ext) = try await operation()
                guard (1...MobileFile.limit).contains(data.count) else { throw LinkError.invalid }
                let file = MobileFile(ext: ext, size: data.count, bytes: data)
                if !session.send(.attach, to: id, file: file, onAccepted: {
                    inserted = true
                    Task { try? await Task.sleep(for: .seconds(2)); inserted = false }
                }) { session.warning = "The selected terminal changed. Choose the attachment again." }
            } catch { session.warning = "Choose a readable photo or file up to 8 MB." }
        }
    }
}
