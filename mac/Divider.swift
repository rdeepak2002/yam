import SwiftUI

/// Keep drag capture in AppKit when a pointer crosses a live NSView.
struct SplitDivider: NSViewRepresentable {
    let verticalStack: Bool
    let onDrag: (CGFloat, Bool) -> Void
    let reset: () -> Void
    var sidebar = false

    func makeNSView(context: Context) -> DividerHandle { DividerHandle() }
    func updateNSView(_ view: DividerHandle, context: Context) {
        view.verticalStack = verticalStack
        view.sidebar = sidebar
        view.onDrag = onDrag
        view.reset = reset
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DividerHandle, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

final class DividerHandle: NSView {
    var verticalStack = false
    var sidebar = false
    var onDrag: ((CGFloat, Bool) -> Void)?
    var reset: (() -> Void)?
    private var startPoint: CGPoint?
    private var lastDelta: CGFloat = 0
    private var watchdog: Task<Void, Never>?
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
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
                                  owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        let active = startPoint != nil
        if sidebar && !active && !hovered {
            NSColor.separatorColor.setFill()
            CGRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
        } else {
            NSColor(active ? Ink.blue : hovered ? Ink.hover : Ink.chrome).setFill()
            bounds.fill()
        }
        NSColor(active ? .white : Ink.muted.opacity(hovered ? 1 : 0.7)).setFill()
        let handle = verticalStack
            ? CGRect(x: bounds.midX - 15, y: bounds.midY - 1, width: 30, height: 2)
            : CGRect(x: bounds.midX - 1, y: bounds.midY - 15, width: 2, height: 30)
        NSBezierPath(roundedRect: handle, xRadius: 1, yRadius: 1).fill()
    }
    override func mouseDown(with event: NSEvent) {
        finish()
        if event.clickCount == 2 { reset?(); return }
        startPoint = event.locationInWindow
        lastDelta = 0
        onDrag?(0, false)
        needsDisplay = true
        // A native child app or a system gesture may consume the final up.
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self, startPoint != nil else { return }
                if NSEvent.pressedMouseButtons & 1 == 0 { finish(); return }
            }
        }
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if let window {
            NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        }
        if let newWindow {
            NotificationCenter.default.addObserver(self, selector: #selector(focusLost),
                name: NSWindow.didResignKeyNotification, object: newWindow)
        } else { focusLost() }
        super.viewWillMove(toWindow: newWindow)
    }
    @objc private func focusLost() {
        hovered = false
        finish()
        needsDisplay = true
    }
    private func finish() {
        watchdog?.cancel()
        guard startPoint != nil else { return }
        startPoint = nil
        onDrag?(lastDelta, true)
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) { move(event, finished: false) }
    override func mouseUp(with event: NSEvent) { move(event, finished: true) }
    private func move(_ event: NSEvent, finished: Bool) {
        guard let startPoint else { return }
        lastDelta = verticalStack ? startPoint.y - event.locationInWindow.y : event.locationInWindow.x - startPoint.x
        if finished { finish() } else { onDrag?(lastDelta, false) }
    }
}
