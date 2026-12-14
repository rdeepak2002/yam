import SwiftUI

/// Selection belongs to the connection. Drafts belong to individual panes
/// and stay above the size-dependent branches so unfolding preserves input.
struct Terminals: View {
    let session: MobileSession
    @State private var browsing = false
    @State private var confirm = false
    @State private var drafts = [String: String]()
    @Environment(\.dynamicTypeSize) private var type

    private var selected: SharedPane? { session.panes.first { $0.id == session.selected } }
    private var alerts: Int { session.panes.filter { $0.alert != nil }.count }

    var body: some View {
        GeometryReader { area in
            let split = area.size.width >= 748 && !type.isAccessibilitySize
            let tabs = !split && area.size.width >= 520 && area.size.height > 420 && session.panes.count > 1
            HStack(spacing: 0) {
                if split {
                    library.frame(width: min(312, area.size.width * 0.32))
                    Divider()
                }
                VStack(spacing: 0) {
                    if let selected {
                        header(selected, showLibrary: !split, tabs: tabs)
                        if tabs { shortcuts }
                        TerminalDetail(session: session, pane: selected, line: draft(selected.id))
                            .id(selected.id)
                    } else {
                        offline
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .onChange(of: split) { _, visible in if visible { browsing = false } }
        }
        .background(Color(uiColor: .secondarySystemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $browsing) {
            library.presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .confirmationDialog("Remove this pairing?", isPresented: $confirm) {
            Button("Forget Mac", role: .destructive) { session.forget() }
        }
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
            Button("Retry Now") { session.reconnect() }.buttonStyle(.borderedProminent)
            Button("Forget Mac", role: .destructive) { confirm = true }
        }
    }

    private func header(_ pane: SharedPane, showLibrary: Bool, tabs: Bool) -> some View {
        HStack(spacing: 12) {
            if showLibrary {
                Button { browsing = true } label: {
                    Image(systemName: "sidebar.left").font(.title3).frame(width: 44, height: 44)
                        .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            if alerts > 0 {
                                Text("\(alerts)").font(.caption2.bold()).foregroundStyle(.white)
                                    .frame(width: 18, height: 18).background(.orange, in: Circle()).offset(x: 4, y: -4)
                            }
                        }
                }.accessibilityLabel("Shared terminals, \(alerts) alerts")
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(tabs ? pane.space : pane.name).font(.headline)
                Text(tabs ? "\(session.panes.count) shared terminals" : [pane.space, pane.agent].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline).foregroundStyle(.secondary)
            }.lineLimit(1).layoutPriority(1)
            Spacer(minLength: 0)
            Menu {
                if pane.input {
                    Button("Focus on Mac", systemImage: "macwindow") { session.send(.focus, to: pane.id) }
                        .disabled(!session.connected || session.sending)
                }
                Button("Forget Mac", systemImage: "link.badge.minus", role: .destructive) { confirm = true }
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(session.connected && pane.phase == "ready" ? .green : .orange).frame(width: 8, height: 8)
                    Text(pane.machine).font(.subheadline.weight(.medium)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2.bold())
                }.padding(.horizontal, 12).padding(.vertical, 9)
                    .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
            }.tint(.primary).accessibilityLabel("\(pane.machine), \(pane.phase), options")
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }

    private var shortcuts: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(session.panes) { item in
                        let active = item.id == session.selected
                        Button { session.select(item.id) } label: {
                            Label(item.name, systemImage: item.alert == nil ? "terminal" : "bell.badge.fill")
                                .font(.subheadline.weight(.medium)).lineLimit(1).padding(12)
                                .foregroundStyle(active ? Color.blue : Color.secondary)
                                .background(active ? Color.blue.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 10))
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
                    .font(.subheadline).foregroundStyle(.secondary)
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
        }.frame(maxWidth: .infinity).background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
    }

    private func row(_ pane: SharedPane) -> some View {
        let active = pane.id == session.selected
        return Button {
            session.select(pane.id)
            browsing = false
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: pane.alert == nil ? "terminal" : "bell.badge.fill")
                    .foregroundStyle(pane.alert != nil ? Color.orange : active ? .blue : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text([pane.machine, pane.agent, pane.input ? nil : "View only"].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if !active, let alert = pane.alert { Text(alert).foregroundStyle(.primary).font(.caption).lineLimit(2) }
                }
            }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(active ? Color.blue.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct TerminalDetail: View {
    let session: MobileSession
    let pane: SharedPane
    @Binding var line: String
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if let alert = pane.alert {
                Label(alert, systemImage: "bell.badge.fill").font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.vertical, 10).background(.orange.opacity(0.16))
            }
            GeometryReader { area in
                ScrollView {
                    Text(session.output.isEmpty ? "Waiting for terminal…" : session.output)
                        .font(.system(.footnote, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).padding(16)
                        .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .topLeading)
                }.defaultScrollAnchor(.bottomLeading).scrollDismissesKeyboard(.interactively)
            }
            Divider()
            if pane.input {
                controls.disabled(!session.connected || session.sending)
            } else {
                Label(pane.phase == "ready" ? "View only · Enable input on the Mac" : pane.phase.capitalized,
                      systemImage: pane.phase == "ready" ? "lock" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(.secondary).font(.footnote).padding()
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
                TextField("Send to \(pane.name)", text: $line).focused($typing).submitLabel(.send)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(line.isEmpty).accessibilityLabel("Send and press Return")
            }.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func submit() {
        guard !line.isEmpty, session.send(.submit, to: pane.id, text: line) else { return }
        line = ""
    }
}
