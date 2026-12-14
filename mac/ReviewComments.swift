import SwiftUI

struct ReviewPoint: Hashable {
    let side: String
    let line: Int
    var label: String { "\(side == "new" ? "New" : "Old") line \(line)" }
}

struct ReviewComment: Decodable, Identifiable {
    let id, host, cwd, path, layer, hash, side, body: String
    let line: Int
    let resolved: Bool
    var point: ReviewPoint { ReviewPoint(side: side, line: line) }

    func matches(_ file: FileItem) -> Bool { path == file.path && layer == file.layer }
}

struct CommentCard: View {
    let note: ReviewComment
    var outdated = false
    let resolve: (ReviewComment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Image(systemName: "person.crop.circle.fill").font(.title3).foregroundStyle(Ink.accent)
                Text("You").bold()
                Text(note.point.label).foregroundStyle(Ink.muted)
                if outdated { Text("Outdated").foregroundStyle(Ink.amber) }
                Spacer(minLength: 4)
                Button { resolve(note) } label: {
                    Label(note.resolved ? "Reopen" : "Resolve", systemImage: note.resolved ? "arrow.uturn.backward" : "checkmark.circle")
                }.buttonStyle(.bordered).controlSize(.small)
            }.padding(9).background(Ink.chrome)
            Divider()
            Text(verbatim: note.body).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(12)
        }.font(.system(size: 13))
            .background(Ink.base)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.border))
    }
}

struct CommentComposer: View {
    let point: ReviewPoint
    @Binding var text: String
    let cancel: () -> Void
    let submit: (String) async throws -> Void
    @State private var sending = false
    @State private var failure: String?
    @FocusState private var editing: Bool
    private var message: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Leave a comment").bold()
                Text(point.label).foregroundStyle(Ink.muted)
            }
            TextField("Write a comment…", text: $text, axis: .vertical)
                .lineLimit(3...12).textFieldStyle(.plain).padding(9).focused($editing)
                .background(Ink.base, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(editing ? Ink.accent : Ink.border))
                .disabled(sending)
            Text("Agents in this space can read open comments. Nothing is posted to GitHub.")
                .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            if let failure { Text(failure).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if message.unicodeScalars.count > 4000 { Text("Limit comments to 4,000 characters.").foregroundStyle(Ink.amber) }
                Spacer()
                Button("Cancel", action: cancel).disabled(sending)
                Button(sending ? "Checking…" : "Add comment") {
                    sending = true
                    let value = message
                    Task {
                        defer { sending = false }
                        do { try await submit(value); cancel() }
                        catch { failure = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).tint(Color(hex: 0x1F883D))
                    .help("Add comment  ⌘↩")
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(sending || message.isEmpty || message.unicodeScalars.count > 4000)
            }
        }.font(.system(size: 13)).padding(12).background(Ink.chrome)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.border))
            .task {
                // Wait until the lazy diff row has joined the window's key loop.
                await Task.yield()
                if !Task.isCancelled { editing = true }
            }
    }
}

/// Includes comments whose file was removed, staged or changed since review.
struct CommentHistory: View {
    let notes: [ReviewComment]
    let files: [FileItem]
    let current: FileItem?
    let hash: String?
    let resolve: (ReviewComment) -> Void
    let select: (FileItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Review comments").font(.headline)
                Spacer()
                Button("Done") { dismiss() }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(notes) { note in
                        let file = files.first(where: note.matches)
                        let outdated = file == nil || (file?.id == current?.id && hash != nil && hash != note.hash)
                        VStack(alignment: .leading, spacing: 6) {
                            Button("\(note.layer) · \(note.path)") {
                                if let file { select(file); dismiss() }
                            }.buttonStyle(.link).lineLimit(1).truncationMode(.middle).disabled(file == nil)
                            CommentCard(note: note, outdated: outdated, resolve: resolve)
                        }
                    }
                }
            }
        }.padding(15).frame(width: 440, height: 400)
    }
}
