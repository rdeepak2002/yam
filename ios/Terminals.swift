import SwiftUI

private extension SharedPane {
    var icon: String { alert == nil ? symbol ?? "terminal" : "bell.fill" }
    var host: String { machine == "local" ? "Local" : machine }
}

/// Selection belongs to the connection. Drafts belong to individual panes
/// and stay above the size-dependent branches so unfolding preserves input.
struct Terminals: View {
    let session: MobileSession
    @Environment(\.palette) private var palette
    @State private var browsing = false
    @State private var confirm = false
    @State private var single = false
    @State private var drafts = [String: String]()
    @Environment(\.dynamicTypeSize) private var type

    private var selected: SharedPane? { session.panes.first { $0.id == session.selected } }
    private var alerts: Int { session.panes.filter { $0.alert != nil }.count }

    var body: some View {
        VStack(spacing: 0) {
            if session.demonstrating { demoBar }
            layout
        }
    }

    private var demoBar: some View {
        HStack {
            Label("Offline demo", systemImage: "play.circle").font(.subheadline.weight(.medium))
            Spacer()
            Button("Exit Demo") { session.exitDemo() }.fontWeight(.medium)
        }.padding(.horizontal, 16).frame(minHeight: 44).background(Color(hex: palette.selected))
    }

    private var layout: some View {
        GeometryReader { area in
            let wide = area.size.width >= 748 && !type.isAccessibilitySize
            let siblings = session.panes.filter { $0.group == selected?.group }
            let canCompare = wide && siblings.count > 1
            let pair = canCompare && !single
            let sidebar = wide && (!pair || area.size.width >= 1080)
            let tabs = !sidebar && !pair && !type.isAccessibilitySize && area.size.height > 420 && session.panes.count > 1
            let visible = panels(in: siblings, paired: pair)
            let second = visible.first { $0.id != session.selected }?.id
            HStack(spacing: 0) {
                if sidebar {
                    library.frame(width: min(312, area.size.width * 0.28))
                    Divider()
                }
                VStack(spacing: 0) {
                    if let selected {
                        header(selected, showLibrary: !sidebar, tabs: tabs || pair,
                               showMark: !sidebar && area.size.width >= 520, canCompare: canCompare)
                        if tabs { shortcuts }
                        HStack(spacing: 0) {
                            ForEach(visible) { pane in
                                if pane.id != visible.first?.id { Divider() }
                                let focused = selected.id == pane.id
                                VStack(spacing: 0) {
                                    if pair { panelTitle(pane, focused: focused) }
                                    TerminalDetail(session: session, pane: pane, line: draft(pane.id), focused: focused)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        }
                    } else { offline }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: sidebar) { _, visible in if visible { browsing = false } }
            .onChange(of: second, initial: true) { _, id in session.watch(id) }
        }
        .foregroundStyle(Color(hex: palette.text))
        .background(Color(hex: palette.chrome).ignoresSafeArea())
        .sheet(isPresented: $browsing) {
            library.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .confirmationDialog("Remove this pairing?", isPresented: $confirm) {
            Button("Forget Mac", role: .destructive) { session.forget() }
        }
    }

    private func panels(in siblings: [SharedPane], paired: Bool) -> [SharedPane] {
        guard let selected else { return [] }
        guard paired else { return [selected] }
        let other = siblings.first { $0.id == session.companion && $0.id != selected.id }
            ?? siblings.first { $0.id != selected.id }
        return siblings.filter { $0.id == selected.id || $0.id == other?.id }
    }

    private func panelTitle(_ pane: SharedPane, focused: Bool) -> some View {
        Button { session.select(pane.id) } label: {
            HStack {
                Label(pane.name, systemImage: pane.icon).font(.subheadline.weight(.semibold))
                Spacer()
                Text(pane.host).font(.caption).foregroundStyle(Color(hex: palette.muted))
            }.lineLimit(1).padding(.horizontal, 14).frame(minHeight: 44)
                .background(Color(hex: focused ? palette.selected : palette.hover))
                .overlay(alignment: .bottom) { if focused { Color(hex: palette.blue).frame(height: 2) } }
        }.buttonStyle(.plain).accessibilityAddTraits(focused ? .isSelected : [])
    }

    private func draft(_ id: String) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }

    private var offline: some View {
        ContentUnavailableView {
            Label(session.connected ? "No shared terminals" : session.status, systemImage: "macbook.and.iphone")
        } description: {
            Text("Check Settings → Mobile on your Mac. If sharing was restarted, pair again with the new code.")
        } actions: {
            Link("Setup Guide", destination: Guide.setup)
            Button("Retry Now") { session.reconnect() }.buttonStyle(.borderedProminent)
            Button("Forget Mac", role: .destructive) { confirm = true }
        }
    }

    private func header(_ pane: SharedPane, showLibrary: Bool, tabs: Bool, showMark: Bool, canCompare: Bool) -> some View {
        HStack(spacing: 12) {
            if showLibrary {
                Button { browsing = true } label: {
                    Image(systemName: "sidebar.left").font(.title3).frame(width: 44, height: 44)
                        .background(Color(hex: palette.selected), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            if alerts > 0 {
                                Text("\(alerts)").font(.caption2.bold()).foregroundStyle(.white)
                                    .frame(width: 18, height: 18).background(Color(hex: palette.amber), in: Circle()).offset(x: 4, y: -4)
                            }
                        }
                }.accessibilityLabel("Shared terminals, \(alerts) alerts")
            }
            if showMark { ProjectMark(id: pane.group, name: pane.space, size: 30) }
            VStack(alignment: .leading, spacing: 3) {
                Text(tabs ? pane.space : pane.name).font(.headline)
                Text(tabs ? "\(session.panes.count) shared terminals" : [pane.space, pane.agent].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(Color(hex: palette.muted))
            }.lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            if canCompare {
                Button { single.toggle() } label: {
                    Image(systemName: single ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(single ? "Show two panels" : "Expand selected panel")
            }
            if !canCompare || single {
                HStack(spacing: 5) {
                    Circle().fill(session.connected && pane.phase == "ready" ? Color(hex: palette.green) : Color(hex: palette.amber)).frame(width: 8, height: 8)
                    Text(pane.host).font(.caption.weight(.medium)).lineLimit(1).truncationMode(.middle)
                }.accessibilityLabel("\(pane.host), \(pane.phase)")
            }
            Menu {
                if pane.input && !session.demonstrating {
                    Button("Focus on Mac", systemImage: "macwindow") { session.send(.focus, to: pane.id) }
                        .disabled(!session.connected || session.sending)
                }
                ModePicker()
                Link("Setup Guide", destination: Guide.setup)
                Link("Mobile Privacy", destination: Guide.privacy)
                if !session.demonstrating {
                    Button("Forget Mac", systemImage: "link.badge.minus", role: .destructive) { confirm = true }
                }
            } label: {
                Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
            }.tint(Color(hex: palette.text)).accessibilityLabel("Settings and help")
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var shortcuts: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(session.panes) { item in
                        let active = item.id == session.selected
                        Button { session.select(item.id) } label: {
                            Label(item.name, systemImage: item.icon)
                                .font(.subheadline.weight(.medium)).lineLimit(1).padding(12)
                                .foregroundStyle(Color(hex: active ? palette.accent : palette.muted))
                                .background(active ? Color(hex: palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        }.id(item.id)
                    }
                }.padding(.horizontal, 12)
            }.scrollIndicators(.hidden).padding(.bottom, 8)
                .onChange(of: session.selected, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
        }
    }

    private var library: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Spaces").font(.title2.bold())
                    Spacer()
                    if browsing { Button("Done") { browsing = false }.fontWeight(.medium) }
                }
                Label(session.status, systemImage: session.connected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .font(.subheadline).foregroundStyle(Color(hex: palette.muted))
                    .symbolRenderingMode(.multicolor)
                let groups = session.panes.reduce(into: [SharedPane]()) { items, pane in
                    if !items.contains(where: { $0.group == pane.group }) { items.append(pane) }
                }
                ForEach(groups, id: \.group) { group in
                    let space = group.space
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            ProjectMark(id: group.group, name: space, size: 30)
                            Text(space).font(.headline).lineLimit(1)
                        }.padding(.leading, 6).padding(.bottom, 4)
                        ForEach(session.panes.filter { $0.group == group.group }) { pane in
                            row(pane)
                        }
                    }
                }
            }.padding(.horizontal, 16).padding(.top, 24)
        }.frame(maxWidth: .infinity).foregroundStyle(Color(hex: palette.text))
            .background(Color(hex: palette.chrome).ignoresSafeArea())
    }

    private func row(_ pane: SharedPane) -> some View {
        let active = pane.id == session.selected
        return Button {
            session.select(pane.id)
            browsing = false
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: pane.icon)
                    .foregroundStyle(Color(hex: pane.alert != nil ? palette.amber : active ? palette.accent : palette.muted))
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text([pane.host, pane.agent, pane.input ? nil : "View only"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color(hex: palette.muted)).lineLimit(2)
                    if !active, let alert = pane.alert { Text(alert).foregroundStyle(Color(hex: palette.text)).font(.caption).lineLimit(2) }
                }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(active ? Color(hex: palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct TerminalDetail: View {
    let session: MobileSession
    @Environment(\.palette) private var palette
    let pane: SharedPane
    @Binding var line: String
    let focused: Bool
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if let alert = pane.alert {
                Label(alert, systemImage: "bell.fill").font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(hex: palette.text)).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10).background(Color(hex: palette.amber).opacity(0.16))
            }
            GeometryReader { area in
                ScrollView {
                    let content = session.text(for: pane.id)
                    Text(content.isEmpty ? "Waiting for terminal…" : content)
                        .font(.system(area.size.width > 650 ? .body : .footnote, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(16)
                        .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .topLeading)
                }.defaultScrollAnchor(.bottomLeading).scrollDismissesKeyboard(.interactively)
            }.background(Color(hex: palette.base))
            Divider()
            if !focused {
                Button("Focus panel") { session.select(pane.id) }
                    .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 48)
            } else if pane.input {
                controls.disabled(!session.connected || session.sending)
            } else {
                Label(pane.phase == "ready" ? "View only · Enable input on the Mac" : pane.phase.capitalized,
                      systemImage: pane.phase == "ready" ? "lock" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(Color(hex: palette.muted)).font(.footnote).padding()
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button("Esc") { session.send(.escape, to: pane.id) }
                Button { session.send(.up, to: pane.id) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Up")
                Button { session.send(.down, to: pane.id) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Down")
                Button("Return") { session.send(.enter, to: pane.id) }
                Spacer(minLength: 0)
                if typing {
                    Button { typing = false } label: { Image(systemName: "keyboard.chevron.compact.down") }
                        .accessibilityLabel("Hide keyboard")
                }
            }.buttonStyle(.bordered).font(.subheadline.weight(.medium))
            HStack {
                TextField(session.demonstrating ? "Try test, diff or help" : "Send to \(pane.name)", text: $line).focused($typing).submitLabel(.send)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(line.isEmpty).accessibilityLabel("Send and press Return")
            }.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
                .background(Color(hex: palette.base), in: RoundedRectangle(cornerRadius: 18))
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func submit() {
        guard !line.isEmpty, session.send(.submit, to: pane.id, text: line) else { return }
        line = ""
    }
}
