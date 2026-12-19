import AppKit

/// Converts AppKit input to the native window’s coordinate system. Keep the
/// gesture state here so a detach can always release an outstanding press.
@MainActor
final class WindowInput {
    // CoreGraphics exports this setter on macOS but does not include it in
    // the public Swift overlay. Probe availability instead of a hard link.
    private typealias SetLocalPoint = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setLocalPoint: SetLocalPoint? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetLocalPoint.self)
    }()
    static var supported: Bool { setLocalPoint != nil }
    private(set) var lastPoint: CGPoint?
    private var scrollHover = ScrollHover()
    private var firstDrag: CGPoint?
    private var heldButtons = [Int64: CGEvent]()
    private var initialMotion: Task<Void, Never>?
    private var latest: CGEvent?

    func key(_ event: NSEvent, to window: CGWindowID) -> CGEvent? {
        // Preserve the hardware key and modifiers, but address the app's
        // actual window rather than sending it a reference to the YAM host.
        let flagsOnly = event.type == .flagsChanged
        let key = NSEvent.keyEvent(with: event.type, location: .zero, modifierFlags: event.modifierFlags,
                                   timestamp: event.timestamp, windowNumber: Int(window), context: nil,
                                   characters: flagsOnly ? "" : event.characters ?? "",
                                   charactersIgnoringModifiers: flagsOnly ? "" : event.charactersIgnoringModifiers ?? "",
                                   isARepeat: !flagsOnly && event.isARepeat, keyCode: event.keyCode)
        guard let copy = (key?.cgEvent ?? event.cgEvent)?.copy() else { return nil }
        copy.flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
        if let lastPoint { copy.location = lastPoint }
        return copy
    }

    func pointer(_ event: NSEvent, at point: CGPoint, in sourceRect: CGRect, window: CGWindowID,
                 forward: (CGEvent) -> Void) {
        guard let original = event.cgEvent, Self.supported else { return }
        let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        // Blender and other viewport applications use the last motion event
        // to resolve a button press, including a click before any hover event.
        func post(_ copy: CGEvent) {
            copy.location = point
            var flags = original.flags
            // A nonactivating click sent to a background window may carry a
            // synthetic Command bit. Don't turn that into a new-tab gesture.
            // Physical and session-wide Command clicks keep their modifiers.
            if flags.contains(.maskCommand), original.getIntegerValueField(.eventSourceUnixProcessID) != 0,
               !CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand) {
                flags.remove(.maskCommand)
            }
            copy.flags = flags
            Self.setLocalPoint?(copy, CGPoint(x: point.x - sourceRect.minX, y: point.y - sourceRect.minY))
            copy.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
            copy.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
            forward(copy)
        }
        let relative = CGPoint(x: point.x - sourceRect.minX, y: sourceRect.maxY - point.y)
        let wheel = event.type == .scrollWheel
        if !wheel { scrollHover = ScrollHover() }
        let enter = wheel && scrollHover.needsMove(at: point, in: WindowTarget(id: window, frame: sourceRect),
                                                   phase: event.phase, time: event.timestamp)
        if down || enter,
           let move = NSEvent.mouseEvent(with: .mouseMoved, location: relative, modifierFlags: event.modifierFlags,
                                         timestamp: event.timestamp, windowNumber: Int(window), context: nil,
                                         eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent?.copy() {
            post(move)
        }
        guard let copy = NSEvent.mouseEvent(with: wheel ? .mouseMoved : event.type, location: relative, modifierFlags: event.modifierFlags,
                               timestamp: event.timestamp, windowNumber: Int(window), context: nil,
                               eventNumber: wheel ? 0 : event.eventNumber, clickCount: wheel ? 0 : event.clickCount,
                               pressure: wheel ? 0 : event.pressure)?.cgEvent?.copy()
        else { return }
        if wheel {
            copy.type = .scrollWheel
            let fields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                .scrollWheelEventDeltaAxis3, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                .scrollWheelEventPointDeltaAxis3, .scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase,
                .scrollWheelEventMomentumPhase, .scrollWheelEventScrollCount]
            for field in fields { copy.setIntegerValueField(field, value: original.getIntegerValueField(field)) }
            for field in [CGEventField.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis3] {
                copy.setDoubleValueField(field, value: original.getDoubleValueField(field))
            }
        } else {
            copy.setIntegerValueField(.mouseEventButtonNumber, value: Int64(event.buttonNumber))
            copy.setIntegerValueField(.mouseEventClickState, value: original.getIntegerValueField(.mouseEventClickState))
            copy.setDoubleValueField(.mouseEventPressure, value: original.getDoubleValueField(.mouseEventPressure))
        }
        if let lastPoint, event.type != .scrollWheel {
            copy.setDoubleValueField(.mouseEventDeltaX, value: point.x - lastPoint.x)
            copy.setDoubleValueField(.mouseEventDeltaY, value: point.y - lastPoint.y)
        }
        lastPoint = point
        post(copy)
    }

    func deliver(_ event: CGEvent, to source: WindowSource, frame: CGRect) {
        // For a rapid Blender drag the gizmo can enter continuous pointer
        // grab between two samples. Deliver the initial burst as a unit
        // before the app starts reading the global cursor instead of events.
        if event.type == .leftMouseDragged, let start = firstDrag,
           latest != nil || hypot(event.location.x - start.x, event.location.y - start.y) > 6 {
            latest = event
            if initialMotion == nil {
                initialMotion = Task { [weak self] in
                    do { // Limit the initial burst to one 120 Hz input interval.
                    try await Task.sleep(for: .milliseconds(8)) } catch { return }
                    self?.flush(to: source, frame: frame)
                }
            }
            return
        }
        flush(to: source, frame: frame)
        post(event, to: source, frame: frame)
    }

    private func flush(to source: WindowSource, frame: CGRect) {
        guard let latest else { return }
        initialMotion?.cancel()
        initialMotion = nil
        self.latest = nil
        post(latest, to: source, frame: frame)
    }

    private func post(_ event: CGEvent, to source: WindowSource, frame sourceRect: CGRect) {
        // AppKit may otherwise discard intermediate movement while the
        // host waits for native focus, especially for fast forwarded drags.
        if event.type == .leftMouseDragged { event.flags.insert(.maskNonCoalesced) }
        let button = event.getIntegerValueField(.mouseEventButtonNumber)
        switch event.type {
        case .leftMouseDown:
            heldButtons[button] = event
            firstDrag = source.bundle == "org.blenderfoundation.blender" ? event.location : nil
        case .leftMouseDragged:
            if let start = firstDrag {
                // Blender starts a transform at the first motion past its
                // threshold. A coalesced drag can arrive at the endpoint in
                // one event, producing a zero-distance transform.
                let delta = CGPoint(x: event.location.x - start.x, y: event.location.y - start.y)
                if max(abs(delta.x), abs(delta.y)) >= 4 { firstDrag = nil }
                if let step = WindowGesture.blenderDragStep(delta), let lead = event.copy() {
                    let point = CGPoint(x: start.x + step.x, y: start.y + step.y)
                    lead.location = point
                    Self.setLocalPoint?(lead, CGPoint(x: point.x - sourceRect.minX, y: point.y - sourceRect.minY))
                    lead.setDoubleValueField(.mouseEventDeltaX, value: step.x)
                    lead.setDoubleValueField(.mouseEventDeltaY, value: step.y)
                    event.setDoubleValueField(.mouseEventDeltaX, value: delta.x - step.x)
                    event.setDoubleValueField(.mouseEventDeltaY, value: delta.y - step.y)
                    lead.postToPid(source.pid)
                }
            }
            heldButtons[button] = event
        case .rightMouseDown, .rightMouseDragged, .otherMouseDown, .otherMouseDragged:
            heldButtons[button] = event
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            heldButtons[button] = nil
            if event.type == .leftMouseUp { firstDrag = nil }
        default: break
        }
        event.postToPid(source.pid)
    }

    func cancel(_ source: WindowSource?) {
        initialMotion?.cancel()
        initialMotion = nil
        latest = nil
        lastPoint = nil
        scrollHover = ScrollHover()
        firstDrag = nil
        defer { heldButtons.removeAll() }
        guard !heldButtons.isEmpty, let source, source.frame != nil, source.owner != nil else { return }
        for held in heldButtons.values {
            guard let up = held.copy() else { continue }
            switch up.type {
            case .rightMouseDown, .rightMouseDragged: up.type = .rightMouseUp
            case .otherMouseDown, .otherMouseDragged: up.type = .otherMouseUp
            default: up.type = .leftMouseUp
            }
            up.postToPid(source.pid)
        }
    }
}
