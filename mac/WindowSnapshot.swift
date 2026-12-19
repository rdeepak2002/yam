import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// One serial producer per stalled stream. Keep synchronous window reads and
/// pixel conversion off the main thread and off the live stream's video queue.
actor WindowSnapshot {
    // The producer gives up the buffer after conversion. The renderer's
    // serial video queue is the sole consumer of its sample attachments.
    struct Frame: @unchecked Sendable {
        let sample: CMSampleBuffer
    }

    // Older Core Graphics single-window capture is no longer exposed by the
    // macOS 15 SDK. Use it only where present and already authorized. The
    // ScreenCaptureKit snapshot path remains available on other systems.
    private typealias ReadWindow = @convention(c) (CGRect, CGWindowListOption, CGWindowID,
                                                   CGWindowImageOption) -> Unmanaged<CGImage>?
    private static let readWindow: ReadWindow? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        return unsafeBitCast(symbol, to: ReadWindow.self)
    }()

    private var pool: CVPixelBufferPool?
    private var size = CGSize.zero

    func capture(window: CGWindowID, pixels: CGSize) -> Frame? {
        guard window != kCGNullWindowID, let read = Self.readWindow, CGPreflightScreenCaptureAccess(),
              let image = read(.null, .optionIncludingWindow, window, .boundsIgnoreFraming)?.takeRetainedValue()
        else { return nil }
        return sample(image, pixels: pixels)
    }

    func sample(_ image: CGImage, pixels: CGSize) -> Frame? {
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        if pixels != size || pool == nil {
            let attributes: [CFString: Any] = [
                kCVPixelBufferWidthKey: Int(pixels.width), kCVPixelBufferHeightKey: Int(pixels.height),
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferCGBitmapContextCompatibilityKey: true
            ]
            guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess
            else { return nil }
            size = pixels
        }
        var output: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &output) == kCVReturnSuccess,
              let output, CVPixelBufferLockBaseAddress(output, []) == kCVReturnSuccess else { return nil }
        do {
            defer { CVPixelBufferUnlockBaseAddress(output, []) }
            // Keep the display profile. Converting every Retina frame to
            // generic RGB on the CPU can consume an entire refresh interval.
            let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
            let format = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            guard let base = CVPixelBufferGetBaseAddress(output),
                  let context = CGContext(data: base, width: Int(pixels.width), height: Int(pixels.height),
                                          bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(output),
                                          space: space, bitmapInfo: format) else { return nil }
            CVBufferSetAttachment(output, kCVImageBufferCGColorSpaceKey, space, .shouldPropagate)
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(origin: .zero, size: pixels))
        }
        return Self.makeFrame(output)
    }

    private static func makeFrame(_ output: CVPixelBuffer) -> Frame? {
        var description: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: output,
                                                            formatDescriptionOut: &description) == noErr,
              let description else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()),
                                        decodeTimeStamp: .invalid)
        var frame: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: output,
                                                      formatDescription: description, sampleTiming: &timing,
                                                      sampleBufferOut: &frame) == noErr else { return nil }
        return frame.map(Frame.init)
    }
}
