import AppKit

/// AppKit lays out in points from the bottom left. Window Server coordinates
/// start at the top left of the primary screen, even on a secondary display.
struct WindowProjection {
    let source: CGRect
    let viewport: CGRect
    private let scale: CGFloat

    init(source: CGRect, bounds: CGRect) {
        self.source = source
        // Fixed-size apps stay at their natural size until the pane is too small.
        let ratio = min(1, bounds.width / max(source.width, 1), bounds.height / max(source.height, 1))
        scale = ratio
        let width = source.width * ratio
        let height = source.height * ratio
        viewport = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                          width: width, height: height)
    }

    func point(_ local: CGPoint) -> CGPoint? {
        guard scale > 0, !source.isEmpty else { return nil }
        return CGPoint(x: source.minX + (local.x - viewport.minX) / scale,
                       y: source.minY + (viewport.maxY - local.y) / scale)
    }

    // Never put an unscaled native window over a neighbour, even briefly.
    static func fitsInPlace(_ frame: CGRect, inside pane: CGRect) -> Bool {
        !pane.isEmpty && !frame.isEmpty && abs(frame.minX - pane.minX) <= 1 &&
            abs(frame.maxX - pane.maxX) <= 1 && abs(frame.minY - pane.minY) <= 1 &&
            abs(frame.maxY - pane.maxY) <= 1
    }

    static func screenFrame(_ rect: CGRect, primary: CGRect) -> CGRect {
        CGRect(x: (rect.minX - primary.minX).rounded(), y: (primary.maxY - rect.maxY).rounded(),
               width: rect.width.rounded(), height: rect.height.rounded())
    }

    /// Keep the title bar reachable if the original display was disconnected.
    static func reachable(_ original: CGRect, on screens: [CGRect]) -> CGRect {
        guard let main = screens.first else { return original }
        let title = CGRect(origin: original.origin, size: CGSize(width: original.width, height: 24))
        if screens.contains(where: {
            let visible = $0.intersection(title)
            return visible.width >= 64 && visible.height >= 12
        }) { return original }
        let size = CGSize(width: min(original.width, main.width), height: min(original.height, main.height))
        return CGRect(x: (main.midX - size.width / 2).rounded(), y: (main.midY - size.height / 2).rounded(),
                      width: size.width, height: size.height)
    }

    static func pixels(for size: CGSize, density: CGFloat) -> CGSize {
        let scale = min(density, 2560 / max(1, size.width))
        return CGSize(width: max(2, floor(size.width * scale)), height: max(2, floor(size.height * scale)))
    }
}

struct WindowTarget: Equatable {
    let id: CGWindowID
    let frame: CGRect
}

/// Check for a real window move in Window Server coordinates. A toolbar
/// item drag or resize must never take ownership of the app window.
struct WindowMove {
    let frame: CGRect
    let start: CGPoint

    init?(frame: CGRect, start: CGPoint) {
        guard frame.contains(start), start.y - frame.minY < 84,
              frame.width >= 100, frame.height >= 60 else { return nil }
        self.frame = frame
        self.start = start
    }

    func follows(_ point: CGPoint, current: @autoclosure () -> CGRect?) -> Bool {
        let dx = point.x - start.x, dy = point.y - start.y
        guard hypot(dx, dy) > 10, let now = current(), now.size == frame.size else { return false }
        // WindowServer often reports the window one or two frames behind
        // the cursor. Still require real translation and reject a resize.
        let wx = now.minX - frame.minX, wy = now.minY - frame.minY
        guard hypot(wx, wy) > 8, dx * wx + dy * wy > 0 else { return false }
        return hypot(wx - dx, wy - dy) <= min(64, 10 + 0.25 * hypot(dx, dy))
    }
}

/// Establish hover on entry. Interleaving a synthetic mouse move with
/// every wheel delta forces browsers to hit-test a stationary pointer
/// repeatedly, including during the momentum tail of a trackpad gesture.
struct ScrollHover {
    private var previous: (point: CGPoint, target: WindowTarget, time: TimeInterval)?

    mutating func needsMove(at point: CGPoint, in target: WindowTarget, phase: NSEvent.Phase,
                            time: TimeInterval) -> Bool {
        defer { previous = (point, target, time) }
        guard let previous, previous.point == point, previous.target == target else { return true }
        // Traditional wheels may never supply a began phase.
        return phase.contains(.began) || time - previous.time > 0.25
    }
}

/// A press owns its drag and release, even across a divider or if the
/// mouse-down opened a new sheet over the parent window.
struct WindowGesture {
    private var buttons = [Int: WindowTarget]()

    // A coalesced Blender drag needs a sample past the tool's threshold
    // before the endpoint. Four points along a diagonal can move neither
    // axis far enough. Stay on the path and advance the larger axis by four.
    static func blenderDragStep(_ delta: CGPoint) -> CGPoint? {
        guard hypot(delta.x, delta.y) > 6 else { return nil }
        let span = max(abs(delta.x), abs(delta.y))
        return CGPoint(x: delta.x * 4 / span, y: delta.y * 4 / span)
    }

    // A context menu can consume the right-button release itself.
    var dragging: Bool { buttons[0] != nil || buttons[2] != nil }

    mutating func destination(_ type: NSEvent.EventType, button: Int, at point: CGPoint,
                              in target: WindowTarget) -> WindowTarget? {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Leave native window resize edges to YAM's dividers.
            buttons[button] = target.frame.insetBy(dx: 4, dy: 4).contains(point) ? target : nil
            return buttons[button]
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return buttons[button]
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            return buttons.removeValue(forKey: button)
        case .scrollWheel, .mouseMoved:
            return target.frame.contains(point) ? target : nil
        default:
            return nil
        }
    }
}

/// The two visible destinations, in AppKit screen coordinates (Y increases upward).
struct AppDropLayout {
    enum Zone {
        case tab, panel

        func operation(empty: Bool) -> String {
            switch self {
            case .tab: "tab"
            case .panel: empty ? "choose" : "split"
            }
        }
    }

    // AppKit can report the entire unclipped ancestor as visible, even
    // when the view itself is only the height of the tab strip.
    @MainActor static func visibleBounds(of view: NSView) -> CGRect {
        view.bounds.intersection(view.visibleRect)
    }

    let tabs: CGRect
    let workspace: CGRect

    func destination(at point: CGPoint) -> (zone: Zone, frame: CGRect)? {
        let strip = tabs.intersection(workspace)
        guard !strip.isEmpty, workspace.contains(point) else { return nil }
        if strip.contains(point) { return (.tab, strip) }
        let body = CGRect(x: workspace.minX, y: workspace.minY, width: workspace.width,
                          height: strip.minY - workspace.minY)
        return body.contains(point) ? (.panel, body) : nil
    }
}
