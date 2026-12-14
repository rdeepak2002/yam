import SwiftUI

/// Shares drag feedback across siblings. Only the final drop is sent to
/// Rust. The selected pane and its running view never move during a drag.
@MainActor @Observable
final class DragOrder {
    struct Drop: Equatable {
        let target: String
        let after: Bool
    }
    private(set) var source: String?
    private(set) var drop: Drop?
    var position = ScrollPosition()
    @ObservationIgnored var frames = [String: CGRect]()
    @ObservationIgnored var scroll: ScrollGeometry?
    @ObservationIgnored private var edgeTask: Task<Void, Never>?
    @ObservationIgnored private var location = CGPoint.zero
    let horizontal: Bool

    init(horizontal: Bool = false) { self.horizontal = horizontal }

    private func destination(_ point: CGPoint, in ids: [String]) -> Drop? {
        guard let source, let origin = frames[source] else { return nil }
        let axis = horizontal ? point.x : point.y
        let cross = horizontal ? point.y : point.x
        let range = horizontal ? origin.minY...origin.maxY : origin.minX...origin.maxX
        guard (range.lowerBound - 20 ... range.upperBound + 20).contains(cross) else { return nil }
        let forward = axis > (horizontal ? origin.midX : origin.midY)
        let siblings = ids.compactMap { id -> (String, CGRect)? in
            guard id != source, let rect = frames[id] else { return nil }
            return (id, rect)
        }
        // A small bias makes a center-to-center drag swap adjacent rows.
        let next = siblings.first { _, rect in
            (horizontal ? rect.midX : rect.midY) > axis + (forward ? 4 : -4)
        }
        guard let target = next ?? siblings.last else { return nil }
        return Drop(target: target.0, after: next == nil)
    }

    func update(_ id: String, point: CGPoint, in ids: [String]) {
        guard ids.count > 1 else { return }
        source = id
        location = point
        drop = destination(point, in: ids)
        if edgeTask == nil {
            edgeTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(30)) } catch { return }
                    guard let self, source == id else { return }
                    if advance() { drop = destination(location, in: ids) }
                }
            }
        }
    }

    private func advance() -> Bool {
        guard let scroll, drop != nil else { return false }
        let offset = horizontal ? scroll.contentOffset.x : scroll.contentOffset.y
        let size = horizontal ? scroll.containerSize.width : scroll.containerSize.height
        let length = horizontal ? scroll.contentSize.width : scroll.contentSize.height
        let cursor = horizontal ? location.x : location.y
        let shift: CGFloat = cursor < 18 ? -12 : cursor > size - 18 ? 12 : 0
        let next = max(0, min(length - size, offset + shift))
        guard next != offset else { return false }
        if horizontal { position.scrollTo(x: next) } else { position.scrollTo(y: next) }
        return true
    }

    func finish(_ id: String, point: CGPoint, in ids: [String], workspace: Workspace) {
        defer { cancel(id) }
        guard source == id, let result = destination(point, in: ids) else { return }
        workspace.send(["reorder", id, result.target] + (result.after ? ["--after"] : []))
    }

    func cancel(_ id: String) {
        guard source == id else { return }
        edgeTask?.cancel()
        edgeTask = nil
        source = nil
        drop = nil
    }
}

private struct ReorderHandle: ViewModifier {
    let id: String
    let ids: [String]
    let order: DragOrder
    let workspace: Workspace
    @GestureState private var dragging = false

    func body(content: Content) -> some View {
        content.simultaneousGesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .scrollView)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { order.update(id, point: $0.location, in: ids) }
                .onEnded { order.finish(id, point: $0.location, in: ids, workspace: workspace) }
        )
        .onChange(of: dragging) { if !dragging { order.cancel(id) } }
    }
}

extension View {
    func reorderHandle(_ id: String, in ids: [String], order: DragOrder, workspace: Workspace) -> some View {
        modifier(ReorderHandle(id: id, ids: ids, order: order, workspace: workspace))
    }

    // Space headers are handles, but the insertion marker belongs below
    // the entire group, including all of its expanded tabs.
    func reorderSlot(_ id: String, order: DragOrder) -> some View {
        let after = order.drop?.after == true
        let horizontal = order.horizontal
        return opacity(order.source == id ? 0.55 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .scrollView) } action: { order.frames[id] = $0 }
            .onDisappear { order.frames[id] = nil; order.cancel(id) }
            .overlay(alignment: horizontal ? (after ? .trailing : .leading) : (after ? .bottom : .top)) {
                if order.drop?.target == id {
                    Capsule().fill(Ink.blue).frame(width: horizontal ? 3 : nil, height: horizontal ? nil : 3)
                        .allowsHitTesting(false)
                }
            }
    }

    func reorderViewport(_ order: DragOrder) -> some View {
        @Bindable var order = order
        return self.scrollPosition($order.position)
            .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, new in order.scroll = new }
    }
}
