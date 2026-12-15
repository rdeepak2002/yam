import SwiftUI

struct ReviewPoint: Hashable {
    let side: String
    let line: Int
    var label: String { "\(side == "new" ? "New" : "Old") line \(line)" }
}

struct ReviewComment: Decodable, Identifiable {
    let id, host, cwd, path, layer, hash, side, body: String
    let line: Int
    struct Reply: Decodable, Identifiable {
        let id, body: String
    }
    let replies: [Reply]
    let resolved: Bool
    var point: ReviewPoint { ReviewPoint(side: side, line: line) }

    func matches(_ file: FileItem) -> Bool { path == file.path && layer == file.layer }
}

struct CommentCard: View {
    let note: ReviewComment
    var outdated = false
    let command: ([String]) -> Void
    @State private var draft = ""
    @State private var composing = false
    @State private var editingID: String?
    @State private var deletingID: String?

    private var deletingThread: Bool { deletingID == note.id && !note.replies.isEmpty }
    private var submitLabel: String {
        if editingID != nil { return "Save changes" }
        return note.resolved ? "Reply and reopen" : "Reply"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text(note.point.label).foregroundStyle(Ink.muted)
                if outdated { Text("Outdated").foregroundStyle(Ink.amber) }
                Spacer(minLength: 4)
                Button {
                    command(["resolve", note.id] + (note.resolved ? ["--reopen"] : []))
                } label: {
                    Label(note.resolved ? "Reopen" : "Resolve",
                          systemImage: note.resolved ? "arrow.uturn.backward" : "checkmark.circle")
                }.buttonStyle(.bordered).controlSize(.small).disabled(composing)
            }.padding(9).background(Ink.chrome)
            message(note.id, note.body)
            ForEach(note.replies) { reply in
                message(reply.id, reply.body)
            }
            Divider()
            if composing && editingID == nil {
                composer
            } else if !composing {
                Button {
                    begin(nil, text: "")
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }.buttonStyle(.link).padding(10)
            }
        }.font(.system(size: 13))
            .background(Ink.base)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Ink.border))
            .alert(deletingThread ? "Delete this entire thread?" : "Delete this comment?",
                   isPresented: Binding(get: { deletingID != nil }, set: { if !$0 { deletingID = nil } }),
                   presenting: deletingID) { id in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { command(["delete-comment", id]) }
            } message: { _ in
                Text(deletingThread ? "The comment and all its replies will be removed. This can’t be undone."
                                     : "This can’t be undone.")
            }
    }

    private func message(_ id: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            if editingID == id {
                composer
            } else {
                HStack {
                    Image(systemName: id == note.id ? "person.crop.circle.fill" : "arrowshape.turn.up.left")
                        .foregroundStyle(Ink.accent)
                    Text("You").bold()
                    Spacer()
                    Menu {
                        Button("Edit…") { begin(id, text: body) }
                        Button(id == note.id && !note.replies.isEmpty ? "Delete Thread…" : "Delete…",
                               role: .destructive) { deletingID = id }
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 24, height: 20)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel(id == note.id ? "Comment actions" : "Reply actions")
                        .help("Edit or delete").disabled(composing)
                }.padding(.horizontal, 10).padding(.top, 6)
                Text(verbatim: body).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(10)
            }
        }
    }

    private func begin(_ id: String?, text: String) {
        editingID = id
        draft = text
        composing = true
    }

    private var composer: some View {
        CommentComposer(point: note.point, heading: editingID == nil ? "Reply" : "Edit comment",
                        submitLabel: submitLabel, text: $draft, cancel: {
            composing = false
            editingID = nil
            draft = ""
        }) { text in
            if let editingID { command(["edit-comment", editingID, text]) }
            else { command(["reply", note.id, text]) }
        }
    }
}

struct CommentComposer: View {
    let point: ReviewPoint
    var heading = "Leave a comment"
    var submitLabel = "Add comment"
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
                Text(heading).bold()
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
                Button(sending ? "Checking…" : submitLabel) {
                    sending = true
                    let value = message
                    Task {
                        defer { sending = false }
                        do { try await submit(value); cancel() }
                        catch { failure = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent).tint(Color(hex: 0x1F883D))
                    .help(submitLabel + "  ⌘↩")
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
    let command: ([String]) -> Void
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
                            CommentCard(note: note, outdated: outdated, command: command)
                        }
                    }
                }
            }
        }.padding(15).frame(width: 440, height: 400)
    }
}
