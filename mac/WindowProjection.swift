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

    static func screenFrame(_ rect: CGRect, primary: CGRect) -> CGRect {
        CGRect(x: (rect.minX - primary.minX).rounded(), y: (primary.maxY - rect.maxY).rounded(),
               width: rect.width.rounded(), height: rect.height.rounded())
    }

    static func pixels(for size: CGSize, density: CGFloat) -> CGSize {
        let scale = min(density, 2560 / max(1, size.width))
        return CGSize(width: max(2, floor(size.width * scale)), height: max(2, floor(size.height * scale)))
    }
}

/// Only pass a drag or release through if its press reached this pane. A drag
/// that started inside the app can end outside it, including over a divider.
struct WindowGesture {
    private var buttons = Set<Int>()

    mutating func accepts(_ type: NSEvent.EventType, button: Int, at point: CGPoint, in frame: CGRect) -> Bool {
        switch type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Leave native window resize edges to YAM's dividers.
            guard frame.insetBy(dx: 4, dy: 4).contains(point) else { return false }
            buttons.insert(button)
            return true
        case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            return buttons.contains(button)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            return buttons.remove(button) != nil
        case .scrollWheel, .mouseMoved:
            return frame.contains(point)
        default:
            return false
        }
    }
}
