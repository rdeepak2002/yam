import SwiftUI

struct NativePane: NSViewRepresentable {
    let pane: Node
    let workspace: Workspace
    func makeNSView(context: Context) -> NSView {
        if let cached = workspace.views[pane.id] { return cached }
        let view: NSView
        if !workspace.settings.allowed(pane) {
            view = NSHostingView(rootView: PausedPanel(workspace: workspace, pane: pane))
        }
        else if pane.type == "selector" { view = NSHostingView(rootView: PanelSelector(workspace: workspace, pane: pane)) }
        else if pane.isTerminal { view = TerminalView(pane, workspace: workspace) }
        else if workspace.settings.embedded(pane) { view = EmbeddedWindow(pane, workspace: workspace) }
        else if pane.type == "browser" { view = BrowserView(pane, workspace: workspace) }
        else if pane.type == "review" { view = NSHostingView(rootView: ReviewView(workspace: workspace, pane: pane)) }
        else if let model = workspace.editor(for: pane) {
            view = NSHostingView(rootView: EditorView(model: model, workspace: workspace))
        }
        else { view = NSTextField(labelWithString: "Unsupported panel type: \(pane.type)") }
        workspace.views[pane.id] = view
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
}

struct MachineLabel: View {
    let node: Node
    var body: some View {
        let label = node.via.map { "Local → " + $0 } ?? (node.machine == "local" ? "Local" : node.machine)
        let icon = Image(systemName: node.machine == "local" ? "laptopcomputer" : "network")
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 4) { icon; Text(label) }.fixedSize()
            icon
        }
        .font(Ink.font(11)).foregroundStyle(Ink.muted).help(label)
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
    }
}

struct SplitControls: View {
    let node: Node
    @ObservedObject var workspace: Workspace
    var body: some View {
        HStack(spacing: 4) {
            if node.isTerminal { TerminalTools(workspace: workspace, node: node) }
            DetachButton(node: node, workspace: workspace)
            if workspace.settings.embedded(node) && workspace.settings.allowed(node) { InputMenu(id: node.id, workspace: workspace) }
            ToolButton("rectangle.split.2x1", "Split Right  ⌘D", size: 22) {
                workspace.create("split", from: node.id)
            }
            ToolButton("rectangle.split.1x2", "Split Down  ⌘⇧D", size: 22) {
                workspace.create("down", from: node.id)
            }
        }
    }
}

private struct DetachButton: View {
    let node: Node
    let workspace: Workspace
    var body: some View {
        if node.type == "window" && workspace.settings.allowed(node) {
            ToolButton("rectangle.portrait.and.arrow.right", "Detach Window · Keep the app open", size: 22) {
                workspace.detach(node)
            }
        }
    }
}

struct Pane: View {
    let node: Node
    @ObservedObject var workspace: Workspace
    var selected: Bool { workspace.state?.pane.id == node.id }
    var body: some View {
        VStack(spacing: 0) {
            if workspace.state?.tab.root.children != nil {
                GeometryReader { geometry in header(width: geometry.size.width) }
                    .frame(height: 30)
                Rectangle().fill(Ink.border).frame(height: 1)
            }
            NativePane(pane: node, workspace: workspace).id(node.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .overlay(alignment: workspace.connections[node.id]?.phase == "controls" ? .topTrailing : .top) {
                    if node.isTerminal {
                        ConnectionBanner(node: node, connection: workspace.connections[node.id])
                    }
                }
        }.background(node.isTerminal && ThemeStore.shared.opacity < 1 ? Color.clear : Ink.base).clipped()
    }
    // A document window draws its full title in the captured frame.
    private var headerTitle: String {
        if node.label.isEmpty, let source = node.appSource, source.document != nil {
            return source.application
        }
        return node.display
    }

    private func header(width: CGFloat) -> some View {
        let compact = width < (node.isTerminal ? 405 : 345)
        let expanded = workspace.zoom == node.id
        let showRestoreLabel = expanded && width >= 520
        return HStack(spacing: 7) {
                if let model = workspace.editor(for: node), !node.source.isEmpty {
                    EditorToolbar(model: model, node: node, width: width - (compact ? 118 : 168)
                                  - (showRestoreLabel ? 100 : 0), split: true)
                } else {
                    PaneSymbol(icon: node.symbol, source: workspace.source(for: node))
                        .foregroundStyle(selected ? Ink.accent : Ink.muted)
                    Text(headerTitle).lineLimit(1).truncationMode(.middle).help(node.display)
                        .foregroundStyle(selected ? Ink.text : Ink.muted)
                }
                if !node.message.isEmpty { Circle().fill(Ink.amber).frame(width: 7, height: 7).help(node.message) }
                Spacer(minLength: 0)
                MachineLabel(node: node)
                if compact {
                    DetachButton(node: node, workspace: workspace)
                    if node.isTerminal && width >= 240 { HStack(spacing: 2) { TerminalTools(workspace: workspace, node: node) } }
                    if workspace.settings.embedded(node) && workspace.settings.allowed(node) { InputMenu(id: node.id, workspace: workspace) }
                    Menu {
                        if node.isTerminal && width < 240 {
                            ForEach([PanelOption.browser, .editor, .review], id: \.self) { option in
                                Button("Switch to \(option.title)") { workspace.selectPanel(option, in: node) }
                            }
                            Divider()
                        }
                        Button("Split Right") { workspace.create("split", from: node.id) }
                        Button("Split Down") { workspace.create("down", from: node.id) }
                        if !expanded {
                            Button("Zoom Pane") { workspace.focus(node.id); workspace.zoom = node.id }
                        }
                    } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                } else {
                    SplitControls(node: node, workspace: workspace)
                }
                if showRestoreLabel {
                    Button { workspace.zoom = nil } label: {
                        Label("Restore split", systemImage: "arrow.down.right.and.arrow.up.left")
                            .font(.system(size: 12, weight: .medium)).fixedSize()
                    }
                    .buttonStyle(.bordered).controlSize(.small).tint(Ink.accent)
                    .accessibilityLabel("Restore split").help("Restore split  ⌘↩")
                } else if expanded {
                    ToolButton("arrow.down.right.and.arrow.up.left", "Restore split  ⌘↩", size: 22, selected: true) {
                        workspace.zoom = nil
                    }
                } else if !compact {
                    ToolButton("arrow.up.left.and.arrow.down.right", "Zoom Pane  ⌘↩", size: 22) {
                        workspace.focus(node.id)
                        workspace.zoom = node.id
                    }
                }
                ToolButton("xmark", "Close Pane  ⌘W", size: 22) { workspace.close(node.id) }
            }
            .font(Ink.font(12)).padding(.leading, 12).padding(.trailing, 5)
            .frame(height: 30).background(selected ? Ink.hover.opacity(0.5) : Ink.base)
            .overlay(alignment: .leading) { if selected { Ink.blue.frame(width: 2).padding(.vertical, 6) } }
            .contentShape(Rectangle()).onTapGesture { workspace.focus(node.id) }
            .contextMenu {
                Button("Rename…") { workspace.rename(node.id, node.label) }
                Button("Split with Preset…") { workspace.focus(node.id); workspace.chooser = "split" }
                Button("Close Pane") { workspace.close(node.id) }
            }
    }
}

extension Node {
    func minimumSpan(vertical: Bool, sizes: [String: CGSize]) -> CGFloat {
        if let children {
            let a = children[0].minimumSpan(vertical: vertical, sizes: sizes)
            let b = children[1].minimumSpan(vertical: vertical, sizes: sizes)
            return down == vertical ? a + 9 + b : max(a, b)
        }
        let native = sizes[id] ?? .zero
        return vertical ? max(115, native.height + 31) : max(235, native.width)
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
                let available = max(1, (down ? proxy.size.height : proxy.size.width) - 9)
                let a = parts[0].minimumSpan(vertical: down, sizes: workspace.minimums)
                let b = parts[1].minimumSpan(vertical: down, sizes: workspace.minimums)
                // If native windows cannot all fit, scale their captures. Locking
                // the ratio to a/(a+b) would leave no room to move the divider.
                let fallback = min(available * 0.25, down ? 115 : 235)
                let crowded = a + b >= available
                let minimum = max(0.02, (crowded ? fallback : a) / available)
                let maximum = min(0.98, 1 - (crowded ? fallback : b) / available)
                let ratio = max(minimum, min(maximum, liveRatio ?? node.ratio?.value ?? 0.5))
                let first = (available * ratio).rounded()
                let layout = down ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
                layout {
                    AnyView(PaneTree(node: parts[0], workspace: workspace)).id(parts[0].id)
                        .frame(width: down ? nil : first, height: down ? first : nil)
                    SplitDivider(verticalStack: down, onDrag: { delta, finished in
                        if dragOrigin == nil { dragOrigin = ratio }
                        let next = max(minimum, min(maximum, (dragOrigin ?? ratio) + delta / available))
                        liveRatio = next
                        if finished {
                            workspace.send(["resize", node.id, String(Double(next))])
                            dragOrigin = nil
                        }
                    }, reset: {
                        liveRatio = 0.5
                        workspace.send(["resize", node.id, "0.5"])
                    }).frame(width: down ? nil : 9, height: down ? 9 : nil)
                        .zIndex(1)
                    AnyView(PaneTree(node: parts[1], workspace: workspace)).id(parts[1].id)
                        .frame(width: down ? nil : available - first, height: down ? available - first : nil)
                }
                .onChange(of: node.ratio?.value) { liveRatio = nil }
            }
        } else { Pane(node: node, workspace: workspace) }
    }
}
