import Foundation
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

final class WindowFrameSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    private var renderer: AVSampleBufferVideoRenderer?
    private let ready: @Sendable (Bool) -> Void
    private let onStop: @Sendable (String) -> Void
    private enum Source { case snapshot, stream }
    private var current: Source?

    // Hand off a newly captured, immutable buffer to the serial video queue.
    // The producer never reads or mutates a sample after this transfer.
    private struct Snapshot: @unchecked Sendable {
        let sample: CMSampleBuffer
        init(_ sample: sending CMSampleBuffer) { self.sample = sample }
    }
    init(renderer: AVSampleBufferVideoRenderer, queue: DispatchQueue, ready: @escaping @Sendable (Bool) -> Void,
         onStop: @escaping @Sendable (String) -> Void) {
        self.renderer = renderer
        self.queue = queue
        self.ready = ready
        self.onStop = onStop
    }

    func attach(to stream: SCStream) throws {
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        if type == .screen { present(sampleBuffer, from: .stream) }
    }

    func enqueueSnapshot(_ frame: sending CMSampleBuffer) {
        let snapshot = Snapshot(frame)
        queue.async { self.present(snapshot.sample, from: .snapshot) }
    }

    // All frames use the stream's serial queue. A slow still must never
    // replace a newer live frame, even if both arrive on the same tick.
    private func present(_ sampleBuffer: CMSampleBuffer, from source: Source) {
        guard let renderer, source == .stream || current != .stream,
              sampleBuffer.isValid, sampleBuffer.imageBuffer != nil else { return }
        if renderer.status == .failed { renderer.flush() }
        if renderer.isReadyForMoreMediaData {
            // A live window should replace any queued, older frame. Audio
            // synchronization and presentation timestamps add input latency.
            if sampleBuffer.numSamples > 0 {
                sampleBuffer.sampleAttachments[0][.displayImmediately] = true as CFBoolean
            }
            renderer.enqueue(sampleBuffer)
            if current != source {
                current = source
                ready(source == .stream)
            }
        }
    }

    // Run on the same serial queue as delivery. A stream can already have
    // frames in flight when stopCapture returns.
    func retire() {
        queue.async {
            self.renderer?.flush(removingDisplayedImage: true, completionHandler: nil)
            self.renderer = nil
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop(error.localizedDescription)
    }
}
