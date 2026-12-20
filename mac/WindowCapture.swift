import Foundation
@preconcurrency import ScreenCaptureKit

/// An app can quit, or a tab can disappear, while replayd is still opening
/// its frame queues. A stop sent before start completes can fail as "already
/// stopped", leaving the new queues alive even after the process exits.
@MainActor
final class WindowCapture {
    private static var pendingStops = 0
    static var draining: Bool { pendingStops != 0 }

    private let startup: Task<Void, Error>
    private var shutdown: (@MainActor () async throws -> Void)?

    // A test can distinguish real video from fallback images without logging
    // any source identifiers, window titles or frame contents.
    private static let tracing = ProcessInfo.processInfo.environment["YAM_TRACE_CAPTURE"] == "1"
    private let traceID = tracing ? UUID().uuidString : nil

    private func trace(_ event: String) {
        guard let traceID else { return }
        FileHandle.standardOutput.write(Data("YAM_CAPTURE \(traceID) \(event)\n".utf8))
    }

    convenience init(_ stream: SCStream) {
        self.init(start: { try await stream.startCapture() },
                  stop: { try await stream.stopCapture() })
    }

    init(start: @escaping @MainActor () async throws -> Void,
         stop: @escaping @MainActor () async throws -> Void) {
        // The view cancels its own work on suspension. Keep the matching
        // start/stop pair independent of that cancellation.
        startup = Task { try await start() }
        shutdown = stop
        trace("starting")
    }

    func waitForStart() async throws {
        try await startup.value
        trace("started")
    }

    func presented(live: Bool) {
        trace(live ? "live" : "snapshot")
    }

    func stop() {
        guard let shutdown else { return }
        self.shutdown = nil
        Self.pendingStops += 1
        Task {
            defer { Self.pendingStops -= 1 }
            guard case .success = await startup.result else {
                trace("failed")
                return
            }
            // The source may already have closed, or macOS stopped it.
            do {
                try await shutdown()
                trace("stopped")
            } catch {
                trace("stop-error")
            }
        }
    }
}
