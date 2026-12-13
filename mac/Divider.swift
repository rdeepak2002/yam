import SwiftUI

/// Keep drag capture in AppKit when a pointer crosses a live NSView.
struct SplitDivider: NSViewRepresentable {
    let verticalStack: Bool
    let onDrag: (CGFloat, Bool) -> Void
    let reset: () -> Void

    func makeNSView(context: Context) -> DividerHandle { DividerHandle() }
    func updateNSView(_ view: DividerHandle, context: Context) {
        view.verticalStack = verticalStack
        view.onDrag = onDrag
        view.reset = reset
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DividerHandle, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class DividerHandle: NSView {
    var verticalStack = false
    var onDrag: ((CGFloat, Bool) -> Void)?
    var reset: (() -> Void)?
    private var startPoint: CGPoint?
    private var hovered = false
    private var tracking: NSTrackingArea?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: verticalStack ? .resizeUpDown : .resizeLeftRight)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let active = hovered || startPoint != nil
        NSColor(active ? Ink.blue : Ink.chrome).setFill()
        bounds.fill()
        if active { return }
        NSColor(Ink.muted.opacity(0.53)).setFill()
        let handle = verticalStack
            ? CGRect(x: bounds.midX - 15, y: bounds.midY - 1, width: 30, height: 2)
            : CGRect(x: bounds.midX - 1, y: bounds.midY - 15, width: 2, height: 30)
        NSBezierPath(roundedRect: handle, xRadius: 1, yRadius: 1).fill()
    }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { reset?(); return }
        startPoint = event.locationInWindow
        onDrag?(0, false)
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) { move(event, finished: false) }
    override func mouseUp(with event: NSEvent) { move(event, finished: true) }
    private func move(_ event: NSEvent, finished: Bool) {
        guard let startPoint else { return }
        let delta = verticalStack ? startPoint.y - event.locationInWindow.y : event.locationInWindow.x - startPoint.x
        onDrag?(delta, finished)
        if finished { self.startPoint = nil; needsDisplay = true }
    }
}
