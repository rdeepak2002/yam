import SwiftUI

struct NativePane: NSViewRepresentable {
    let pane: Node
    let workspace: Workspace
    func makeNSView(context: Context) -> NSView {
        if let cached = workspace.views[pane.id] { return cached }
        let view: NSView
        if pane.isTerminal { view = TerminalView(pane, workspace: workspace) }
        else if pane.type == "browser" { view = BrowserView(pane, workspace: workspace) }
        else { view = NSTextField(labelWithString: "Unsupported panel type: \(pane.type)") }
        workspace.views[pane.id] = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct Pane: View {
    let node: Node
    @ObservedObject var workspace: Workspace
    var selected: Bool { workspace.state?.pane.id == node.id }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Image(systemName: node.symbol).foregroundStyle(selected ? Ink.accent : Ink.muted)
                Text(node.display).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? Ink.text : Ink.muted)
                if !node.message.isEmpty { Circle().fill(Ink.amber).frame(width: 7, height: 7).help(node.message) }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: node.machine == "local" ? "laptopcomputer" : "network")
                    Text(node.via.map { "Local → " + $0 } ?? (node.machine == "local" ? "Local" : node.machine))
                        .lineLimit(1).truncationMode(.middle)
                }.font(.system(size: 11)).foregroundStyle(Ink.muted).layoutPriority(1)
                ToolButton("rectangle.split.2x1", "Split Right  ⌘D", size: 22) {
                    workspace.send(["--from", node.id, "split"])
                }
                ToolButton("rectangle.split.1x2", "Split Down  ⌘⇧D", size: 22) {
                    workspace.send(["--from", node.id, "split", "--down"])
                }
                ToolButton(workspace.zoom == nil ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left", "Toggle Zoom  ⌘↩", size: 22) {
                    workspace.focus(node.id)
                    workspace.zoom = workspace.zoom == nil ? node.id : nil
                }
                ToolButton("xmark", "Close Pane  ⌘W", size: 22) { workspace.close(node.id) }
            }
            .font(.system(size: 12)).padding(.leading, 12).padding(.trailing, 5)
            .frame(height: 32).background(selected ? Color(hex: 0x282A2E) : Ink.base)
            .contentShape(Rectangle()).onTapGesture { workspace.focus(node.id) }
            .contextMenu {
                Button("Rename…") { workspace.rename(node.id, node.label) }
                Button("Split with Preset…") { workspace.focus(node.id); workspace.chooser = "split" }
                Button("Close Pane") { workspace.close(node.id) }
            }
            Rectangle().fill(selected ? Ink.blue.opacity(0.65) : Ink.border).frame(height: 1)
            NativePane(pane: node, workspace: workspace).id(node.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
        }.background(Ink.base).clipped()
    }
}

struct PaneTree: View {
    let node: Node
    @ObservedObject var workspace: Workspace
    @State private var liveRatio: CGFloat?
    @State private var dragOrigin: CGFloat?

    var body: some View {
        if let parts = node.children {
            GeometryReader { proxy in
                let down = node.down == true
                let available = max(1, (down ? proxy.size.height : proxy.size.width) - 5)
                let minimum = min(0.45, (down ? 95.0 : 195.0) / available)
                let ratio = max(minimum, min(1 - minimum, liveRatio ?? node.ratio ?? 0.5))
                let first = (available * ratio).rounded()
                let layout = down ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    AnyView(PaneTree(node: parts[0], workspace: workspace)).id(parts[0].id)
                        .frame(width: down ? nil : first, height: down ? first : nil)
                    Rectangle().fill(Ink.chrome)
                        .frame(width: down ? nil : 5, height: down ? 5 : nil)
                        .contentShape(Rectangle())
                        .onHover { inside in
                            if inside { (down ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).push() }
                            else { NSCursor.pop() }
                        }
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { value in
                                if dragOrigin == nil { dragOrigin = ratio }
                                let delta = down ? value.translation.height : value.translation.width
                                liveRatio = max(minimum, min(1 - minimum, (dragOrigin ?? ratio) + delta / available))
                            }
                            .onEnded { _ in
                                workspace.send(["resize", node.id, String(Double(liveRatio ?? ratio))])
                                dragOrigin = nil
                            })
                        .onTapGesture(count: 2) {
                            liveRatio = 0.5
                            workspace.send(["resize", node.id, "0.5"])
                        }
                    AnyView(PaneTree(node: parts[1], workspace: workspace)).id(parts[1].id)
                        .frame(width: down ? nil : available - first, height: down ? available - first : nil)
                }
                .onChange(of: node.ratio) { liveRatio = nil }
            }
        } else { Pane(node: node, workspace: workspace) }
    }
}
