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
