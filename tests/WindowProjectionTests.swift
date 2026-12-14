import AppKit

@main
enum WindowProjectionTests {
    static func main() {
        let primary = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let upperLeft = CGRect(x: -1100, y: 1300, width: 600, height: 400)
        let source = WindowProjection.screenFrame(upperLeft, primary: primary)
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

        var gesture = WindowGesture()
        let margin = small.point(CGPoint(x: 150, y: 20))!
        precondition(!gesture.accepts(.leftMouseDown, button: 0, at: margin, in: source))
        precondition(!gesture.accepts(.leftMouseDragged, button: 0, at: control, in: source))
        precondition(!gesture.accepts(.leftMouseUp, button: 0, at: control, in: source))
        precondition(!gesture.accepts(.scrollWheel, button: 0, at: margin, in: source))
        precondition(gesture.accepts(.scrollWheel, button: 0, at: control, in: source))
        precondition(gesture.accepts(.leftMouseDown, button: 0, at: control, in: source))
        precondition(gesture.accepts(.otherMouseDown, button: 2, at: control, in: source))
        precondition(gesture.accepts(.leftMouseDragged, button: 0, at: margin, in: source))
        precondition(gesture.accepts(.leftMouseUp, button: 0, at: margin, in: source))
        precondition(!gesture.accepts(.rightMouseUp, button: 1, at: control, in: source))
        precondition(gesture.accepts(.otherMouseUp, button: 2, at: margin, in: source))
        print("Native window scaling, negative origins, margins and independent button releases passed")
    }
}
