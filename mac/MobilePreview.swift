import AppKit
import CoreImage
import WebKit

/// Render only the requested panel. A hidden app has no frame until it is
/// brought back on the Mac. Never fall back to a whole-window screenshot.
enum MobilePreview {
    private static let context = CIContext(options: [.cacheIntermediates: false])

    // Some virtual Macs have a display but no working hardware encoder.
    private static let software = CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false])
    private static let tracing = ProcessInfo.processInfo.environment["YAM_TRACE_CAPTURE"] == "1"

    @MainActor static func jpeg(from view: NSView) async -> Data? {
        let image: CIImage
        if let terminal = view as? TerminalView {
            guard let frame = await terminal.mobileImage() else { return nil }
            return await encode(frame, terminal: true)
        } else if let browser = view as? BrowserView {
            browser.layoutSubtreeIfNeeded()
            let web = browser.web
            let size = web.bounds.size
            guard size.width > 0, size.height > 0 else {
                if tracing { NSLog("WebKit has no drawable bounds (%@)", NSStringFromSize(size)) }
                return nil
            }
            let config = WKSnapshotConfiguration()
            config.afterScreenUpdates = false
            config.snapshotWidth = NSNumber(value: min(size.width, 960))
            let snapshot: NSImage
            do {
                snapshot = try await web.takeSnapshot(configuration: config)
            } catch {
                if tracing { NSLog("WebKit snapshot failed (%ld)", (error as NSError).code) }
                return nil
            }
            guard let frame = snapshot.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                if tracing { NSLog("WebKit snapshot has no image representation") }
                return nil
            }
            image = CIImage(cgImage: frame)
        } else if let app = view as? EmbeddedWindow, let frame = app.mobileFrame() {
            image = frame
        } else {
            return nil
        }
        return await encode(image)
    }

    static func encode(_ image: CIImage, terminal: Bool = false) async -> Data? {
        let longest = max(image.extent.width, image.extent.height)
        guard longest.isFinite, longest > 0, let rgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // Leave space in the framed reply for Base64 overhead and pane metadata.
        // Detailed previews (e.g. Blender's splash screen during a split)
        // can still exceed the transport limit at 640 px.
        let edges = terminal ? [2048, 1536, 1280, 960, 640, 512, 384, 256] : [1280, 960, 640, 512, 384, 256]
        let options = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): terminal ? 0.88 : 0.71]
        var previous: CGFloat = 0
        for edge in edges {
            let scale = min(1, CGFloat(edge) / longest)
            if previous == scale { continue }
            previous = scale
            let small = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let data = context.jpegRepresentation(of: small, colorSpace: rgb, options: options)
                ?? software.jpegRepresentation(of: small, colorSpace: rgb, options: options)
            if let data, data.count <= 104 * 1024 { return data }
        }
        if tracing { NSLog("Could not encode a bounded JPEG (%@)", NSStringFromSize(image.extent.size)) }
        return nil
    }
}
