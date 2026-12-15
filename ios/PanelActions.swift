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

    var body: some View {
        NavigationStack {
            Form {
                Section(pane.space) {
                    Picker("Panel", selection: $kind) {
                        ForEach(pane.panelKinds ?? [], id: \.self) { item in Text(item.label).tag(item) }
                    }
                    if kind == .browser || kind == .editor {
                        TextField(kind == .browser ? "https://example.com" : "src/main.swift", text: $value)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .keyboardType(kind == .browser ? .URL : .default)
                    }
                    if pane.placeholder != true {
                        Picker("Open on Mac", selection: $placement) {
                            Text("New tab").tag(PanelPlacement.tab)
                            Text("Split right").tag(PanelPlacement.split)
                            Text("Split below").tag(PanelPlacement.down)
                        }
                    }
                }
                Button("Open " + kind.label) {
                    if session.send(.open, to: pane.id, text: value, kind: kind, placement: placement) { dismiss() }
                }
                .disabled(!session.connected || session.sending || session.selected != pane.id ||
                          (kind == .editor && value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
            .navigationTitle("New panel").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: kind) { value = "" }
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
