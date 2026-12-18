import AppKit

@main
struct TerminalImagesTests {
    @MainActor static func main() throws {
        let image = NSImage(size: NSSize(width: 9, height: 6))
        image.lockFocus()
        NSColor.systemOrange.setFill()
        NSRect(origin: .zero, size: image.size).fill()
        image.unlockFocus()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setData(image.tiffRepresentation!, forType: .tiff)
        let copied = try TerminalImages.sources(board)
        precondition(copied.count == 1)
        let (metadata, png) = try TerminalImages.prepare(copied[0], limit: 8192)
        precondition(metadata.ext == "png" && png.starts(with: [137, 80, 78, 71]))
        let drag = NSPasteboard.withUniqueName()
        defer { drag.releaseGlobally() }
        let original = drag.changeCount
        let marker = NSPasteboard.PasteboardType("org.chromium.chromium-initiated-drag")
        drag.declareTypes([marker, .png], owner: nil)
        drag.setData(Data(), forType: marker)
        drag.setData(png, forType: .png)
        precondition(TerminalImages.chromeImage(drag, since: original) == png)
        precondition(TerminalImages.chromeImage(drag, since: drag.changeCount) == nil)
        precondition(TerminalImages.chromeImage(board, since: -1) == nil)
        drag.declareTypes([marker, .fileURL], owner: nil)
        drag.setString("file:///example.png", forType: .fileURL)
        precondition(TerminalImages.chromeImage(drag, since: original) == nil)
        let (document, _) = try TerminalImages.prepare(.document(png, "swift"), limit: 8192)
        precondition(document.ext == "swift" && document.sha256 == metadata.sha256)
        for invalid in ["../file", "x/y", "a;whoami", "png\n", "\\", ""] {
            do {
                _ = try TerminalImages.prepare(.document(png, invalid), limit: 8192)
                fatalError("accepted an unsafe extension")
            } catch TerminalImages.Issue.format {}
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        try png.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        board.clearContents()
        board.writeObjects([url as NSURL])
        let file = try TerminalImages.sources(board)
        let (disk, data) = try TerminalImages.prepare(file[0], limit: png.count)
        precondition(disk.sha256 == metadata.sha256 && data == png)
        let pdf = url.deletingPathExtension().appendingPathExtension("pdf")
        let pdfBytes = Data("%PDF-1.7\n".utf8) + Data([0, 128, 255])
        try pdfBytes.write(to: pdf)
        defer { try? FileManager.default.removeItem(at: pdf) }
        board.clearContents()
        board.writeObjects([pdf as NSURL])
        let (attachment, snapshot) = try TerminalImages.prepare(TerminalImages.sources(board)[0], limit: 128)
        try Data("updated".utf8).write(to: pdf, options: .atomic)
        precondition(attachment.ext == "pdf" && snapshot == pdfBytes)
        let note = url.deletingPathExtension().appendingPathExtension("swift")
        let contents = Data("print(42)\n".utf8)
        try contents.write(to: note)
        defer { try? FileManager.default.removeItem(at: note) }
        board.clearContents()
        board.writeObjects([note as NSURL])
        let (header, text) = try TerminalImages.prepare(TerminalImages.sources(board)[0], limit: 128)
        precondition(header.ext == "swift" && text == contents)
        do {
            _ = try TerminalImages.prepare(file[0], limit: png.count - 1)
            fatalError("oversized file accepted")
        } catch TerminalImages.Issue.size {}
        do {
            _ = try TerminalImages.prepare(.bytes(Data("not an image".utf8)), limit: 100)
            fatalError("invalid image accepted")
        } catch TerminalImages.Issue.format {}
    }
}
