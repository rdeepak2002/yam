import SwiftUI

@MainActor
enum Ink {
    static func font(_ size: CGFloat) -> Font {
        ThemeStore.shared.font.map { .custom($0, size: size) } ?? .system(size: size)
    }
    static var captionFont: Font { ThemeStore.shared.font.map { .custom($0, size: 10) } ?? .caption }
    static var codeStyle: Bool { ThemeStore.shared.style == .vscode }
    private static var palette: Palette { ThemeStore.shared.palette }
    static var base: Color { Color(hex: palette.base) }
    static var chrome: Color { Color(hex: palette.chrome) }
    static var border: Color { Color(hex: palette.border) }
    static var hover: Color { Color(hex: palette.hover) }
    static var selected: Color { Color(hex: palette.selected) }
    static var blue: Color { Color(hex: palette.blue) }
    static var accent: Color { Color(hex: palette.accent) }
    static var text: Color { Color(hex: palette.text) }
    static var muted: Color { Color(hex: palette.muted) }
    static var green: Color { Color(hex: palette.green) }
    static var amber: Color { Color(hex: palette.amber) }
}

struct ToolButton: View {
    let icon: String
    let label: String
    var size: CGFloat = 26
    var selected = false
    var action: () -> Void
    @State private var hovering = false

    init(_ icon: String, _ label: String, size: CGFloat = 26, selected: Bool = false,
         action: @escaping () -> Void) {
        self.icon = icon; self.label = label; self.size = size
        self.selected = selected; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size > 29 ? 15 : 12, weight: .regular))
                .foregroundStyle(selected ? Ink.accent : hovering || size > 29 ? Ink.text : Ink.muted)
                .frame(width: size, height: size)
                .background(selected ? Ink.selected : hovering ? Ink.hover : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(label).accessibilityLabel(label)
    }
}

extension ProjectMark {
    init(space: Space) { self.init(id: space.id, name: space.name) }
}

struct DragRegion: NSViewRepresentable {
    let workspace: Workspace
    final class DragView: NSView {
        weak var workspace: Workspace?
        private func app(_ sender: NSDraggingInfo) -> URL? {
            guard workspace?.settings.access.windows == true,
                  let items = sender.draggingPasteboard.pasteboardItems, items.count == 1,
                  let path = items[0].string(forType: .fileURL), let url = URL(string: path),
                  url.isFileURL, url.pathExtension.lowercased() == "app" else { return nil }
            return url
        }
        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            app(sender) == nil ? [] : .copy
        }
        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard let url = app(sender), let workspace else { return false }
            workspace.dropApplication(url)
            return true
        }
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) }
            else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.registerForDraggedTypes([.fileURL])
        return view
    }
    func updateNSView(_ nsView: DragView, context: Context) { nsView.workspace = workspace }
}

struct PaneSymbol: View {
    let icon: String
    let source: WindowSource?
    var size: CGFloat = 17
    var body: some View {
        if let source, let image = source.icon {
            Image(nsImage: image).renderingMode(.original).resizable().scaledToFit().frame(width: size, height: size)
        } else {
            Image(systemName: icon).frame(width: size)
        }
    }
}

struct ActionRow: View {
    let icon: String
    let name: String
    var hint = ""
    var selected = false
    var color = Ink.muted
    var source: WindowSource?
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                PaneSymbol(icon: icon, source: source).font(.system(size: 13)).foregroundStyle(color)
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 2)
                if !hint.isEmpty { Text(hint).font(.system(size: 11)).foregroundStyle(Ink.muted) }
            }.padding(.horizontal, 8).frame(height: 27)
                .background(selected ? Ink.selected : hovering ? Ink.hover : .clear, in: RoundedRectangle(cornerRadius: Ink.codeStyle ? 0 : 4))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovering = $0 }
    }
}
