import Foundation

@main
struct WindowCaptureTests {
    enum Failure: Error { case closed }

    @MainActor
    static func waitUntil(_ ready: () -> Bool, line: UInt = #line) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for capture", line: line)
            await Task.yield()
        }
    }

    @MainActor
    static func main() async throws {
        var events = [String]()
        var launch: CheckedContinuation<Void, Never>?
        var release: CheckedContinuation<Void, Never>?
        let early = WindowCapture(start: {
            await withCheckedContinuation { launch = $0 }
            events.append("started")
        }, stop: {
            events.append("stopping")
            await withCheckedContinuation { release = $0 }
            events.append("stopped")
        })
        let view = Task { try await early.waitForStart() }
        await waitUntil { launch != nil }
        view.cancel()
        early.stop()
        early.stop()
        precondition(WindowCapture.draining)
        await Task.yield()
        precondition(events.isEmpty)
        launch?.resume()
        try await view.value
        await waitUntil { release != nil }
        precondition(events == ["started", "stopping"])

        // A different pane can finish first without letting the app quit.
        var secondStops = 0
        let second = WindowCapture(start: {}, stop: {
            secondStops += 1
            throw Failure.closed
        })
        try await second.waitForStart()
        second.stop()
        await waitUntil { secondStops == 1 }
        precondition(WindowCapture.draining)
        release?.resume()
        await waitUntil { !WindowCapture.draining }
        early.stop()
        second.stop()
        precondition(!WindowCapture.draining && secondStops == 1)
        precondition(events == ["started", "stopping", "stopped"])

        let failed = WindowCapture(start: { throw Failure.closed }, stop: {
            preconditionFailure("Attempted to stop a stream that never started")
        })
        failed.stop()
        do {
            try await failed.waitForStart()
            preconditionFailure("Start error did not reach the view")
        } catch Failure.closed {}
        await waitUntil { !WindowCapture.draining }
        print("Capture startup cancellation, overlapping stops, repeated stop and errors passed")
    }
}
