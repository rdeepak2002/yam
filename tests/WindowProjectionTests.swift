import AppKit

@main
enum WindowProjectionTests {
    @MainActor static func main() {
        final class UnclippedStrip: NSView {
            override var visibleRect: CGRect { CGRect(x: 0, y: -723, width: 1059, height: 759) }
        }
        let strip = UnclippedStrip(frame: CGRect(x: 0, y: 723, width: 1059, height: 36))
        precondition(AppDropLayout.visibleBounds(of: strip) == strip.bounds)
        precondition(AppDropLayout.Zone.tab.operation(empty: true) == "tab")
        precondition(AppDropLayout.Zone.tab.operation(empty: false) == "tab")
        precondition(AppDropLayout.Zone.panel.operation(empty: false) == "split")
        precondition(AppDropLayout.Zone.panel.operation(empty: true) == "choose")
        let pane = CGRect(x: -302, y: 20, width: 584, height: 676)
        precondition(WindowProjection.fitsInPlace(pane, inside: pane))
        precondition(WindowProjection.fitsInPlace(pane.offsetBy(dx: 1, dy: -1), inside: pane))
        precondition(!WindowProjection.fitsInPlace(pane.insetBy(dx: 8, dy: 0), inside: pane))
        precondition(!WindowProjection.fitsInPlace(pane.offsetBy(dx: 0, dy: 22), inside: pane))
        precondition(!WindowProjection.fitsInPlace(.zero, inside: .zero))
        let layout = AppDropLayout(tabs: CGRect(x: -720, y: 680, width: 600, height: 35),
                                   workspace: CGRect(x: -720, y: 100, width: 600, height: 615))
        precondition(layout.destination(at: CGPoint(x: -701, y: 680))?.zone == .tab)
        precondition(layout.destination(at: CGPoint(x: -121, y: 679))?.zone == .panel)
        precondition(layout.destination(at: CGPoint(x: -200, y: 100))?.frame.height == 580)
        for point in [CGPoint(x: -721, y: 500), CGPoint(x: -400, y: 715), CGPoint(x: -300, y: 99)] {
            precondition(layout.destination(at: point) == nil)
        }
        let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let upperLeft = CGRect(x: -1100, y: 1300, width: 600, height: 400)
        let source = WindowProjection.screenFrame(upperLeft, primary: primary)
        let title = CGPoint(x: source.midX, y: source.minY + 16)
        precondition(WindowMove(frame: source, start: CGPoint(x: title.x, y: source.midY)) == nil)
        let move = WindowMove(frame: source, start: title)!
        let end = CGPoint(x: title.x + 500, y: title.y - 90)
        let moved = source.offsetBy(dx: 500, dy: -90)
        precondition(move.follows(end, current: moved))
        precondition(move.follows(end, current: moved.offsetBy(dx: -24, dy: 4)))
        precondition(!move.follows(end, current: source.offsetBy(dx: -20, dy: 0)))
        precondition(!move.follows(end, current: nil))
        precondition(!move.follows(end, current: source))
        precondition(!move.follows(end, current: moved.insetBy(dx: 2, dy: 2)))
        precondition(!move.follows(title, current: source))
        let visible = CGRect(x: 0, y: 32, width: 1200, height: 760)
        let external = CGRect(x: -1920, y: -720, width: 1920, height: 1080)
        let saved = CGRect(x: -1440, y: -200, width: 960, height: 880)
        precondition(WindowProjection.reachable(saved, on: [visible, external]) == saved)
        precondition(WindowProjection.reachable(saved, on: [visible]) ==
                     CGRect(x: 120, y: 32, width: 960, height: 760))
        precondition(source == CGRect(x: -1100, y: -583, width: 600, height: 400))
        let large = WindowProjection(source: source, bounds: CGRect(x: 0, y: 0, width: 900, height: 800))
        precondition(large.viewport == CGRect(x: 150, y: 200, width: 600, height: 400))
        let small = WindowProjection(source: source, bounds: CGRect(x: 0, y: 0, width: 300, height: 300))
        precondition(small.viewport == CGRect(x: 0, y: 50, width: 300, height: 200))
        // Both sizes should hit the same point near the upper left of the source.
        let control = small.point(CGPoint(x: 25, y: 230))!
        precondition(control == CGPoint(x: -1050, y: -543))
        precondition(large.point(CGPoint(x: 200, y: 560)) == control)
        precondition(WindowProjection(source: source, bounds: .zero).point(.zero) == nil)
        precondition(WindowProjection.pixels(for: source.size, density: 1) == source.size)
        precondition(WindowProjection.pixels(for: source.size, density: 2) == CGSize(width: 1200, height: 800))
        precondition(WindowProjection.pixels(for: CGSize(width: 1920, height: 1080), density: 2)
                     == CGSize(width: 2560, height: 1440))

        // The first coalesced diagonal could orbit by zero degrees even
        // when a horizontal drag of the same length moved the view.
        for delta in [CGPoint(x: -36, y: -36), CGPoint(x: 36, y: 36),
                      CGPoint(x: -42.5, y: 24), CGPoint(x: 24, y: -42.5),
                      CGPoint(x: 0, y: 45), CGPoint(x: -45, y: 0)] {
            let step = WindowGesture.blenderDragStep(delta)!
            precondition(max(abs(step.x), abs(step.y)) == 4)
            precondition(abs(step.x * delta.y - step.y * delta.x) < 0.0001)
            precondition(step.x * delta.x + step.y * delta.y > 0)
        }
        precondition(WindowGesture.blenderDragStep(.zero) == nil)
        precondition(WindowGesture.blenderDragStep(CGPoint(x: 4, y: 4)) == nil)
        precondition(WindowGesture.blenderDragStep(CGPoint(x: 0, y: 6)) == nil)

        var gesture = WindowGesture()
        let parent = WindowTarget(id: 1, frame: source)
        let sheet = WindowTarget(id: 2, frame: source.insetBy(dx: 170, dy: 120))
        let center = small.point(CGPoint(x: 150, y: 150))!
        let margin = small.point(CGPoint(x: 150, y: 20))!
        precondition(gesture.destination(.leftMouseDown, button: 0, at: margin, in: parent) == nil)
        precondition(gesture.destination(.leftMouseDragged, button: 0, at: control, in: parent) == nil)
        precondition(gesture.destination(.leftMouseUp, button: 0, at: control, in: parent) == nil)
        precondition(gesture.destination(.scrollWheel, button: 0, at: margin, in: parent) == nil)
        precondition(gesture.destination(.scrollWheel, button: 0, at: control, in: parent) == parent)
        var hover = ScrollHover()
        precondition(hover.needsMove(at: center, in: parent, phase: .began, time: 0))
        for tick in 1...120 {
            precondition(!hover.needsMove(at: center, in: parent, phase: .changed, time: Double(tick) / 120))
        }
        precondition(!hover.needsMove(at: center, in: parent, phase: [], time: 1.02))
        precondition(hover.needsMove(at: center, in: parent, phase: .began, time: 1.03))
        precondition(hover.needsMove(at: control, in: parent, phase: .changed, time: 1.04))
        precondition(hover.needsMove(at: center, in: parent, phase: [], time: 1.05))
        precondition(hover.needsMove(at: center, in: sheet, phase: [], time: 1.06))
        precondition(hover.needsMove(at: center, in: sheet, phase: [], time: 2.0))
        // A sheet appears after the initial press. A second button can
        // interact with it, but the original gesture belongs to its parent.
        precondition(gesture.destination(.leftMouseDown, button: 0, at: control, in: parent) == parent)
        precondition(gesture.destination(.rightMouseDown, button: 1, at: control, in: sheet) == nil)
        precondition(gesture.destination(.otherMouseDown, button: 2, at: center, in: sheet) == sheet)
        precondition(gesture.destination(.leftMouseDragged, button: 0, at: margin, in: sheet) == parent)
        precondition(gesture.destination(.leftMouseUp, button: 0, at: margin, in: sheet) == parent)
        precondition(gesture.destination(.rightMouseUp, button: 1, at: center, in: sheet) == nil)
        precondition(gesture.destination(.otherMouseUp, button: 2, at: margin, in: parent) == sheet)
        print("Native window scaling, negative origins, margins and independent button releases passed")
    }
}
