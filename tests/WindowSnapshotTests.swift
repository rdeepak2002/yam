import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

@main
enum WindowSnapshotTests {
    static func main() async {
        // No permissions or real windows. Exercise the same image conversion
        // used by Chrome with a red top half and a blue bottom half.
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 4, width: 8, height: 4))
        context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        let image = context.makeImage()!
        let snapshots = WindowSnapshot()
        let invalid = await snapshots.capture(window: kCGNullWindowID, pixels: imageSize(8))
        precondition(invalid == nil)
        let empty = await snapshots.sample(image, pixels: .zero)
        precondition(empty == nil)
        for side in [8, 8, 16, 4] {
            let frame = await snapshots.sample(image, pixels: imageSize(side))!
            let sample = frame.sample
            precondition(sample.isValid && sample.presentationTimeStamp.isValid)
            let buffer = sample.imageBuffer!
            precondition(CVPixelBufferGetWidth(buffer) == side && CVPixelBufferGetHeight(buffer) == side)
            precondition(CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA)
            precondition(CVBufferCopyAttachment(buffer, kCVImageBufferCGColorSpaceKey, nil) != nil)
            precondition(CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let top = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            let bottom = top.advanced(by: (side - 1) * CVPixelBufferGetBytesPerRow(buffer))
            precondition(top[2] > 240 && top[0] < 15 && bottom[0] > 240 && bottom[2] < 15)
        }
        print("Single-window snapshots, pixel orientation, buffer reuse and resizing passed")
    }

    static func imageSize(_ side: Int) -> CGSize { CGSize(width: side, height: side) }
}
