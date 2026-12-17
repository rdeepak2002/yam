import AVKit
import ImageIO
import PDFKit
import SwiftUI

enum MediaKind {
    case pdf, image, video

    init?(_ path: String) {
        switch (path as NSString).pathExtension.lowercased() {
        case "pdf": self = .pdf
        case "jpg", "jpeg", "heic", "heif", "avif", "png", "gif", "webp", "tif", "tiff", "bmp", "ico": self = .image
        case "mp4", "mov", "m4v", "mpeg", "mpg", "webm": self = .video
        default: return nil
        }
    }

    var symbol: String {
        switch self {
        case .pdf: "doc.richtext"
        case .image: "photo"
        case .video: "film"
        }
    }
}

/// Local previews can seek directly in the validated file. A remote path
/// is never interpreted on the Mac, including when a server sends an error.
final class PreviewFile: Sendable {
    let url: URL
    private let temporary: URL?

    private init(_ url: URL, temporary: URL? = nil) {
        self.url = url
        self.temporary = temporary
    }

    deinit {
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }

    static func open(_ path: String, metadata reply: ProjectReply, in project: ProjectService) async throws -> PreviewFile {
        try Task.checkCancellation()
        guard let size = reply.size, size > 0, let revision = reply.revision else {
            throw ProjectError("The file is empty or unavailable.")
        }
        if project.key.host == "local" {
            guard let file = reply.mediaPath, file.hasPrefix("/") else { throw ProjectError("Missing file path.") }
            return PreviewFile(URL(fileURLWithPath: file))
        }
        guard size <= 256 * 1024 * 1024 else { throw ProjectError("Remote previews are limited to 256 MB.") }
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("yam-preview-" + UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let file = PreviewFile(folder.appendingPathComponent("preview").appendingPathExtension((path as NSString).pathExtension),
                               temporary: folder)
        try Data().write(to: file.url, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: file.url)
        defer { try? output.close() }
        var offset = 0
        while offset < size {
            let result = try await project.request("media", ["path": path, "offset": String(offset), "revision": revision])
            try Task.checkCancellation()
            guard let encoded = result.chunk, let bytes = Data(base64Encoded: encoded),
                  !bytes.isEmpty, bytes.count <= min(size - offset, 768 * 1024) else {
                throw ProjectError("The preview download was interrupted.")
            }
            try output.write(contentsOf: bytes)
            offset += bytes.count
        }
        return file
    }

    func image() async throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 6144,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ProjectError("This image could not be decoded.") }
        return image
    }
}

struct MediaPreview: View {
    @ObservedObject var model: EditorModel
    let kind: MediaKind
    @State private var error: String?
    @State private var content: PreviewContent?

    var body: some View {
        Group {
            if let content {
                PreviewSurface(content: content, model: model)
                    .id(ObjectIdentifier(content))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(kind == .video ? "Video preview" : kind == .pdf ? "PDF preview" : "Image preview")
            } else {
                ProjectNotice(error: error, loading: "Opening preview…") { model.previewRefresh &+= 1 }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: model.previewRefresh) {
            error = nil
            let path = model.pane.source
            var revision: String?
            repeat {
                do {
                    let metadata = try await model.project.request("media", ["path": path])
                    try Task.checkCancellation()
                    if revision == nil || revision != metadata.revision {
                        let file = try await PreviewFile.open(path, metadata: metadata, in: model.project)
                        // A bad image or video should not be fetched again until
                        // its revision changes or the user explicitly retries.
                        revision = metadata.revision
                        let next = try await PreviewContent(file: file, kind: kind)
                        try Task.checkCancellation()
                        guard path == model.pane.source else { return }
                        if let old = content?.view as? PDFView, let page = old.currentPage,
                           let index = old.document?.index(for: page), index != NSNotFound {
                            next.restorePage(index)
                        }
                        self.error = nil
                        content?.pause()
                        content = next
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Stop playback if the underlying file disappears.
                    // A missing file can return with the same revision.
                    if content != nil {
                        content?.pause()
                        content = nil
                        revision = nil
                    }
                    self.error = error.localizedDescription
                }
                repeat {
                    do { try await Task.sleep(for: .seconds(model.pane.machine == "local" ? 1 : 2)) }
                    catch { return }
                } while NSApp.isHidden
            } while !Task.isCancelled && path == model.pane.source
        }
        .onDisappear {
            content?.pause()
            content = nil
        }
    }
}

@MainActor
private final class PreviewContent {
    let file: PreviewFile
    let view: NSView
    func pause() { (view as? AVPlayerView)?.player?.pause() }
    func restorePage(_ index: Int) {
        guard let pdf = view as? PDFView, let document = pdf.document,
              let page = document.page(at: min(index, document.pageCount - 1)) else { return }
        pdf.go(to: page)
    }

    init(file: PreviewFile, kind: MediaKind) async throws {
        self.file = file
        switch kind {
        case .pdf:
            guard let document = PDFDocument(url: file.url), document.pageCount > 0, !document.isLocked else {
                throw ProjectError("This PDF is locked or unreadable.")
            }
            let pdf = PDFView()
            pdf.document = document
            pdf.displayMode = .singlePageContinuous
            pdf.autoScales = true
            pdf.backgroundColor = NSColor(Ink.base)
            view = pdf
        case .image:
            let cg = try await file.image()
            let image = NSImage(cgImage: cg, size: .zero)
            let picture = NSImageView(image: image)
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            picture.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.allowsMagnification = true
            scroll.minMagnification = 1
            scroll.maxMagnification = 12
            picture.frame = scroll.contentView.bounds
            picture.autoresizingMask = [.width, .height]
            scroll.documentView = picture
            view = scroll
        case .video:
            let asset = AVURLAsset(url: file.url, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue
            ])
            guard try await asset.load(.isPlayable), try await !asset.loadTracks(withMediaType: .video).isEmpty else {
                throw ProjectError("This Mac can’t play this video format.")
            }
            let player = AVPlayerView()
            player.player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            player.controlsStyle = .inline
            player.videoGravity = .resizeAspect
            view = player
        }
    }
}

private struct PreviewSurface: NSViewRepresentable {
    let content: PreviewContent
    let model: EditorModel
    func makeNSView(context: Context) -> NSView {
        model.previewView = content.view
        return content.view
    }
    func updateNSView(_ view: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? AVPlayerView)?.player?.pause()
    }
}
