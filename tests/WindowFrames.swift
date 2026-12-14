// Observe only the disposable YAM window. Emit marker state, presentation
// time and redraw count. Never write captured pixels to disk.
import AppKit
import AVFoundation
import ScreenCaptureKit

private final class Meter: NSObject, SCStreamOutput {
    private var last: Int?
    private var count = 0

    // The test app draws a narrow colored bar across the center of its pane.
    // Sample a column safely inside the right pane throughout divider drags.
    func marker(_ image: CVPixelBuffer) -> Int {
        guard CVPixelBufferLockBaseAddress(image, .readOnly) == kCVReturnSuccess else { return -1 }
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return -1 }
        let height = CVPixelBufferGetHeight(image)
        let x = CVPixelBufferGetWidth(image) * 4 / 5
        for y in height / 2 ..< height * 7 / 10 {
            let offset = y * CVPixelBufferGetBytesPerRow(image) + 4 * x
            let pixel = base.advanced(by: offset).assumingMemoryBound(to: UInt8.self)
            // Compare channels so conversion between sRGB and Display P3
            // does not make a pure green appear missing.
            if Int(pixel[1]) - Int(max(pixel[0], pixel[2])) > 78 { return 1 }
            if Int(min(pixel[0], pixel[2])) - Int(pixel[1]) > 78 { return 0 }
        }
        return -1
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                of type: SCStreamOutputType) {
        guard type == .screen, let image = sample.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]],
              let time = info.first?[.displayTime] as? UInt64 else { return }
        count += 1
        let state = marker(image)
        if state != last {
            print(state, AVAudioTime.seconds(forHostTime: time), count)
            fflush(nil)
            last = state
        }
    }
}

@main
struct WindowFrames {
    static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let verify = CommandLine.arguments.last == "--verify-frames"
        guard CommandLine.arguments.count == (verify ? 4 : 3), let pid = pid_t(CommandLine.arguments[1]),
              let number = CGWindowID(CommandLine.arguments[2]), CGPreflightScreenCaptureAccess()
        else { throw CocoaError(.fileReadNoPermission) }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let target = content.windows.first(where: {
            $0.windowID == number && $0.owningApplication?.processID == pid &&
            $0.owningApplication?.bundleIdentifier.hasPrefix("dev.yam.workspace") == true
        }) else { throw CocoaError(.fileNoSuchFile) }
        let config = SCStreamConfiguration()
        config.width = 650
        config.height = 406
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        let filter = SCContentFilter(desktopIndependentWindow: target)
        let meter = Meter()
        if verify {
            // Verify the rendered content independently of the streaming API.
            // These observations cannot measure presentation latency.
            let reader = Task<Void, Never> {
                var count = 0
                while !Task.isCancelled {
                    do {
                        let sample = try await SCScreenshotManager.captureSampleBuffer(
                            contentFilter: filter, configuration: config)
                        guard let image = sample.imageBuffer else { throw CocoaError(.fileReadUnknown) }
                        count += 1
                        print(meter.marker(image), CACurrentMediaTime(), count)
                        fflush(nil)
                        try await Task.sleep(for: .milliseconds(100))
                    } catch {
                        guard !Task.isCancelled else { return }
                        FileHandle.standardError.write(Data("Window observer failed. \(error.localizedDescription)\n".utf8))
                        exit(1)
                    }
                }
            }
            for try await _ in FileHandle.standardInput.bytes { break }
            reader.cancel()
            return
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: nil)
        try stream.addStreamOutput(meter, type: .screen, sampleHandlerQueue: DispatchQueue(label: "meter"))
        try await stream.startCapture()
        for try await _ in FileHandle.standardInput.bytes { break }
        try await stream.stopCapture()
    }
}
