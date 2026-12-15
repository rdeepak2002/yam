import SwiftUI

private extension SharedPane {
    @ViewBuilder func icon(_ palette: Palette, color: Int) -> some View {
        if alert != nil {
            Image(systemName: "bell.fill").foregroundStyle(Color(hex: palette.amber))
        } else if isClaude {
            Image(systemName: "asterisk").foregroundStyle(Color(hex: palette.base == 0xFFFFFF ? 0xB74720 : 0xFF9866))
        } else {
            Image(systemName: symbol ?? "terminal").foregroundStyle(Color(hex: color))
        }
    }
    var agentSubtitle: String? { agent == panelName ? nil : agent }
    var stateLabel: String { activity ?? (alert != nil ? "Needs action" : "Idle") }
    var host: String { machine == "local" ? "Local" : machine }
}

/// Selection belongs to the connection. Drafts belong to individual panes
/// and stay above the size-dependent branches so unfolding preserves input.
struct Terminals: View {
    let session: MobileSession
    @Environment(\.palette) private var palette
    @State private var browsing = false
    @State private var search = ""
    @State private var sidebarHidden = false
    @State private var showAgents = true
    @AppStorage("systemNotifications") private var notices = false
    @State private var alertsOnly = false
    @State private var collapsed = Set<String>()
    @State private var confirm = false
    @State private var adding: SharedPane?
    @State private var closing: SharedPane?
    @State private var closingTab: SharedSpace.Tab?
    @State private var foldedTabs = Set<String>()
    @State private var showHelp = false
    @State private var hiddenAlerts = [String: String]()
    @State private var alertDetail: SharedPane?
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @ScaledMetric(relativeTo: .subheadline) private var tabHeight: CGFloat = 48
    @State private var replacingCode = false
    @AppStorage("completedIntroduction") private var introduced = false
    @AppStorage("appearance") private var mode: MobileMode = .system
    @State private var single = false
    @State private var arrangement = PanelArrangement.automatic
    @State private var ratios = [String: CGFloat]()
    @State private var drafts = [String: String]()
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.verticalSizeClass) private var verticalSize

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
            let selection = PanelSelection(session.panes, selected: session.selected)
            let selected = selection.active
            let siblings = selection.siblings
            let canCompare = wide && siblings.count > 1
            let pair = canCompare && !single
            let canPin = wide && (!pair || area.size.width >= 810)
            let sidebar = canPin && !sidebarHidden && selected != nil
            let tabs = !sidebar && !type.isAccessibilitySize && area.size.height > 420 && siblings.count > (pair ? 2 : 1)
            let visible = selection.visible(paired: pair, companion: session.companion)
            let sidebarWidth = sidebar ? min(312, area.size.width * 0.275) : 0
            let stacked = pair && arrangement.stack(
                width: area.size.width - sidebarWidth,
                height: area.size.height - (tabs ? 216 : 166),
                ratios: visible.compactMap { ratios[$0.id] }
            )
            let split = stacked ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            let second = visible.first { $0.id != session.selected }?.id
            HStack(spacing: 0) {
                if sidebar {
                    library.frame(width: sidebarWidth)
                    Divider()
                }
                VStack(spacing: 0) {
                    if let selected {
                        header(selected, count: siblings.count, canPin: canPin, tabs: tabs || pair,
                               showMark: !sidebar && area.size.width >= 520, canCompare: canCompare)
                        if tabs { shortcuts(siblings) }
                        split {
                            ForEach(visible) { pane in
                                if pane.id != visible.first?.id {
                                    Color.primary.opacity(0.14)
                                        .frame(width: stacked ? nil : 1, height: stacked ? 1 : nil)
                                }
                                let focused = selected.id == pane.id
                                VStack(spacing: 0) {
                                    if pair { panelTitle(pane, focused: focused).contextMenu { panelActions(pane) } }
                                    if let message = pane.alert, hiddenAlerts[pane.id] != message {
                                        banner(pane, message: message)
                                    }
                                    TerminalDetail(session: session, pane: pane)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        }
                        .onPreferenceChange(PanelRatios.self) { ratios = $0 }
                        PanelInput(session: session, pane: selected, line: draft(selected.id))
                            .id(selected.id)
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
        .onChange(of: session.connected) { _, connected in
            if !connected { browsing = false }
        }
        .onChange(of: session.panes) { _, panes in
            guard !hiddenAlerts.isEmpty else { return }
            hiddenAlerts = hiddenAlerts.filter { id, message in
                panes.contains { $0.id == id && $0.alert == message }
            }
        }
        .sheet(item: $alertDetail) { pane in
            NavigationStack {
                ScrollView {
                    Text(pane.alert ?? "").textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle(pane.panelName).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { alertDetail = nil }
                    }
                }
            }.presentationDetents([.medium, .large]).presentationContentInteraction(.scrolls)
        }
        .sheet(item: $adding) { pane in
            NewPanel(session: session, pane: pane)
        }
        .alert("Close panel?", isPresented: Binding(get: { closing != nil }, set: { if !$0 { closing = nil } }), presenting: closing) { panel in
            Button("Close Panel", role: .destructive) { session.select(panel.id); session.send(.close, to: panel.id) }
            Button("Cancel", role: .cancel) {}
        } message: { panel in
            Text(panel.content == nil ? "This ends the terminal session in \(panel.panelName) on \(panel.host)." : "This closes \(panel.panelName) in YAM on your Mac.")
        }
        .alert("Close tab?", isPresented: Binding(get: { closingTab != nil }, set: { if !$0 { closingTab = nil } }), presenting: closingTab) { tab in
            Button("Close Tab", role: .destructive) {
                if let id = tab.panes.first?.id {
                    session.select(id)
                    session.send(.closeTab, to: id, tabMembers: tab.panes.map(\.id))
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { tab in
            Text("This closes all \(tab.panes.count) panels in “\(tab.name)” on your Mac and ends their terminal sessions.")
        }
        .sheet(isPresented: $replacingCode) {
            NavigationStack { PairDevice(session: session, replay: nil) }
        }
        .confirmationDialog("Unpair this Mac?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Unpair", role: .destructive) { _ = session.unpair() }
            Button("Unpair and Reset App", role: .destructive) {
                if session.unpair() {
                    UserDefaults.standard.set(false, forKey: "systemNotifications")
                    introduced = false
                    mode = .system
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Both options forget this Mac and clear local drafts. Reset also restores System appearance and the welcome screen. Your Mac sessions keep running.")
        }
    }

    private func banner(_ pane: SharedPane, message: String) -> some View {
        HStack(spacing: 0) {
            Button { openAlert(pane) } label: {
                HStack {
                    Image(systemName: "bell.fill").foregroundStyle(Color(hex: palette.amber))
                    Text(message).font(.subheadline.weight(.medium)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding(.leading, 14).padding(.vertical, 6).frame(minHeight: 44)
            }.accessibilityHint("Read the full alert")
            Button { hideAlert(pane) } label: {
                Image(systemName: "xmark").font(.subheadline).frame(width: 44, height: 44)
            }.accessibilityLabel("Dismiss banner")
        }
        .buttonStyle(.plain)
        .background(Color(hex: palette.amber).opacity(0.16))
        .task(id: message) {
            do { try await Task.sleep(for: .seconds(7)) } catch { return }
            if !voiceOver { hideAlert(pane) }
        }
    }

    private func hideAlert(_ pane: SharedPane) {
        withAnimation(.easeOut(duration: 0.2)) { hiddenAlerts[pane.id] = pane.alert }
    }

    private func openAlert(_ pane: SharedPane) {
        alertDetail = pane
        hideAlert(pane)
    }

    @ViewBuilder private func bell(_ pane: SharedPane) -> some View {
        if let message = pane.alert, hiddenAlerts[pane.id] == message {
            Button { openAlert(pane) } label: {
                Image(systemName: "bell.fill").foregroundStyle(Color(hex: palette.amber))
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Read alert, \(message)").accessibilityIdentifier("panel.alert")
        }
    }

    private func panelTitle(_ pane: SharedPane, focused: Bool) -> some View {
        HStack(spacing: 0) {
            Button { session.select(pane.id) } label: {
                HStack(spacing: 6) {
                    if pane.alert == nil { pane.icon(palette, color: palette.text) }
                    Text(pane.panelName).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    Text(pane.host).font(.caption).foregroundStyle(Color(hex: palette.muted))
                        .truncationMode(.middle)
                }.lineLimit(1).padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(focused ? .isSelected : [])
            bell(pane)
        }
        .background(Color(hex: focused ? palette.selected : palette.hover))
        .overlay(alignment: .bottom) { if focused { Color(hex: palette.blue).frame(height: 2) } }
    }

    private func draft(_ id: String) -> Binding<String> {
        Binding(get: { drafts[id] ?? "" }, set: { drafts[id] = $0 })
    }

    private var offline: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 16) {
                    Image(systemName: "macbook.and.iphone").font(.largeTitle).foregroundStyle(.secondary)
                    Text(session.connected ? "No shared panels" : session.status)
                        .font(.title2.bold()).multilineTextAlignment(.center)
                    if session.connected {
                        Text("Open a panel or choose what to share in YAM on your Mac.")
                    } else {
                        Text("Keep your Mac awake with YAM open and sharing on in Settings → Mobile.")
                        #if !YAM_APP_STORE
                        if session.usesVPN {
                            Text("Install Tailscale on both devices and connect to the same VPN.")
                        }
                        #endif
                        if let seconds = session.retryIn {
                            Text("Retrying in \(seconds)s").font(.subheadline.monospacedDigit())
                        } else {
                            HStack(spacing: 14) { ProgressView(); Text("Connecting to Mac") }.font(.subheadline)
                        }
                        Button("Retry Now") { session.reconnect() }.buttonStyle(.borderedProminent)
                            .tint(.blue).foregroundStyle(.white).controlSize(.large)
                    }
                    DisclosureGroup("Connection help", isExpanded: $showHelp) {
                        VStack(spacing: 14) {
                            Text(session.destination).font(.footnote.monospacedDigit()).textSelection(.enabled)
                            if !session.connectionHint.isEmpty { Text(session.connectionHint).font(.callout) }
                            #if !YAM_APP_STORE
                            if session.usesVPN { Link("Get Tailscale", destination: Guide.tailscale) }
                            #endif
                            Link("Setup Guide", destination: Guide.setup)
                            Button("Use New Pairing Code") { replacingCode = true }
                            Button("Unpair Mac…", role: .destructive) { confirm = true }
                        }.padding(.top, 12)
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                .multilineTextAlignment(.center).frame(maxWidth: 380)
                .padding(24).frame(maxWidth: .infinity)
                    .frame(minHeight: area.size.height)
            }
        }
    }

    private func header(_ pane: SharedPane, count: Int, canPin: Bool, tabs: Bool, showMark: Bool, canCompare: Bool) -> some View {
        HStack(spacing: canPin ? 8 : 4) {
            if canPin {
                Button { sidebarHidden.toggle() } label: {
                    Image(systemName: "sidebar.left").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel(sidebarHidden ? "Show Spaces" : "Hide Spaces")
            } else {
                Button { browsing = true } label: {
                    Image(systemName: "sidebar.left").font(.title3).frame(width: 44, height: 44)
                        .background(Color(hex: palette.selected), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topTrailing) {
                            if alerts > 0 {
                                Text("\(alerts)").font(.caption2.bold()).foregroundStyle(.white)
                                    .padding(.horizontal, 4).frame(minWidth: 18, minHeight: 18).fixedSize().background(Color(hex: palette.amber), in: Capsule()).offset(x: 4, y: -4)
                            }
                        }
                }.accessibilityLabel("Shared panels, \(alerts) alerts")
            }
            if showMark { ProjectMark(id: pane.group, name: pane.space, size: 30) }
            VStack(alignment: .leading, spacing: 3) {
                Text(tabs ? pane.space : pane.panelName).font(.headline)
                HStack(spacing: 5) {
                    if !canCompare || single {
                        Circle().fill(Color(hex: session.connected && pane.phase == "ready" ? palette.green : palette.amber))
                            .frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(pane.host).font(.caption.weight(.medium)).layoutPriority(1)
                            .accessibilityLabel("\(pane.host), \(pane.phase)")
                    }
                    if canPin || (canCompare && !single) {
                        Text(pane.tabName ?? (tabs ? "\(count) shared panels" : pane.space))
                            .font(.caption).foregroundStyle(Color(hex: palette.muted))
                    }
                }
            }.lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
            if !canCompare || single { bell(pane) }
            if canCompare {
                Button { single.toggle() } label: {
                    Image(systemName: single ? "rectangle.split.2x1" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(single ? "Show two panels" : "Expand selected panel")
            }
            if pane.panelKinds?.isEmpty == false {
                Button { adding = pane } label: {
                    Image(systemName: "plus").font(.title3).frame(width: 44, height: 44)
                }.accessibilityLabel("New panel").disabled(!session.connected || session.sending)
            }
            Menu {
                if pane.canFocus && !session.demonstrating {
                    Button("Focus on Mac", systemImage: "macwindow") { session.send(.focus, to: pane.id) }
                        .disabled(!session.connected || session.sending)
                }
                if !session.demonstrating && session.panes.contains(where: { $0.extendedKeys == true }) {
                    Toggle("Mirror Mac Terminal", isOn: Binding(
                        get: { session.renderTerminal }, set: { session.renderTerminal = $0 }))
                }
                if canCompare && !single {
                    Picker("Panel layout", selection: $arrangement) {
                        ForEach(PanelArrangement.allCases, id: \.self) { layout in
                            Text(layout.rawValue).tag(layout)
                        }
                    }.pickerStyle(.menu)
                }
                if !session.demonstrating { Toggle("System notifications", isOn: $notices) }
                ModePicker()
                Link("Setup Guide", destination: Guide.setup)
                Link("Mobile Privacy", destination: Guide.privacy)
                if !session.demonstrating {
                    Button("Unpair Mac…", systemImage: "link.badge.minus", role: .destructive) { confirm = true }
                }
            } label: {
                Image(systemName: "gearshape").font(.title3).frame(width: 44, height: 44)
            }.tint(Color(hex: palette.text)).accessibilityLabel("Settings and help")
        }.padding(.horizontal, canPin ? 16 : 8).padding(.vertical, 8)
    }

    private func shortcuts(_ panes: [SharedPane]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(panes) { item in
                        let active = item.id == session.selected
                        Button { session.select(item.id) } label: {
                            Label { Text(item.panelName) } icon: {
                                item.icon(palette, color: active ? palette.accent : palette.muted)
                            }
                                .font(.subheadline.weight(.medium)).lineLimit(1).padding(12)
                                .foregroundStyle(Color(hex: active ? palette.accent : palette.muted))
                                .background(active ? Color(hex: palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        }.id(item.id)
                    }
                }.padding(.horizontal, 12)
            }.frame(height: max(46, tabHeight)).scrollIndicators(.hidden).padding(.bottom, 8)
                .onChange(of: session.selected, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
        }
    }

    private var library: some View {
        let groups = SharedSpace.sections(session.panes, matching: search, alertsOnly: alertsOnly)
        return GeometryReader { area in
            // Keep the search field in the same hierarchy as the keyboard opens.
            let compact = verticalSize == .compact || type.isAccessibilitySize
            let pinAgents = !compact && area.size.height >= 500
            let reveal = !compact && search.isEmpty && !alertsOnly ? session.selected : nil
            VStack(spacing: 0) {
                if !compact { libraryHeader.padding(.horizontal, 16) }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if compact { libraryHeader }
                            if groups.isEmpty {
                                Text(alertsOnly ? "No matching alerts" : "No matching panels")
                                    .font(.subheadline).foregroundStyle(Color(hex: palette.muted))
                            }
                            ForEach(groups) { group in
                                let folded = collapsed.contains(group.id) && search.isEmpty && !alertsOnly
                                Button {
                                    if !collapsed.insert(group.id).inserted { collapsed.remove(group.id) }
                                } label: {
                                    HStack {
                                        ProjectMark(id: group.id, name: group.name, size: 30)
                                        Text(group.name).font(.headline).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        if search.isEmpty && !alertsOnly {
                                            Image(systemName: folded ? "chevron.right" : "chevron.down").font(.caption)
                                        }
                                    }.padding(.horizontal, 6).frame(minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!search.isEmpty || alertsOnly)
                                .contextMenu {
                                    if let first = group.panes.first {
                                        Button("Open Space", systemImage: "folder") { visit(first) }
                                        addAction(first)
                                    }
                                    Button(folded ? "Expand Space" : "Collapse Space") {
                                        if !collapsed.insert(group.id).inserted { collapsed.remove(group.id) }
                                    }
                                }
                                if !folded {
                                    ForEach(group.tabs) { tab in tabRows(tab) }
                                }
                            }
                            if !pinAgents { agentList(groups.flatMap(\.panes)) }
                        }.padding(.horizontal, 16).padding(.bottom, 24)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: reveal, initial: true) { _, id in
                        if let id { proxy.scrollTo(id, anchor: .center) }
                    }
                }
                if pinAgents {
                    agentList(groups.flatMap(\.panes)).padding(.horizontal, 14)
                }
            }
            .frame(maxWidth: .infinity).foregroundStyle(Color(hex: palette.text))
            .background(Color(hex: palette.chrome).ignoresSafeArea())
        }
    }

    private var libraryHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Spaces").font(.title2.bold())
                Spacer()
                if browsing { Button("Done") { browsing = false }.fontWeight(.medium) }
            }
            Label(session.status, systemImage: session.connected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                .font(.subheadline).foregroundStyle(Color(hex: palette.muted))
                .symbolRenderingMode(.multicolor)
            HStack {
                HStack {
                    Image(systemName: "magnifyingglass")
                    TextField("Search", text: $search).autocorrectionDisabled()
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Clear search")
                    }
                }.padding(10).background(Color(hex: palette.base), in: RoundedRectangle(cornerRadius: 12))
                if alerts > 0 || alertsOnly {
                    Button { alertsOnly.toggle() } label: {
                        Label("\(alerts)", systemImage: alertsOnly ? "bell.fill" : "bell")
                            .font(.subheadline.weight(.medium)).frame(minWidth: 48, minHeight: 44)
                            .background(alertsOnly ? Color(hex: palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    }.accessibilityLabel("Show only panels with alerts")
                        .accessibilityAddTraits(alertsOnly ? .isSelected : [])
                }
            }
        }.padding(.top, browsing ? 24 : 38).padding(.bottom, 8)
    }

    @ViewBuilder private func agentList(_ panes: [SharedPane]) -> some View {
        let order = ["Needs action", "Working", "Done", "Idle"]
        let agents = panes.filter { $0.agent != nil || $0.alert != nil }.sorted {
            (order.firstIndex(of: $0.stateLabel) ?? 4) < (order.firstIndex(of: $1.stateLabel) ?? 4)
        }
        if !agents.isEmpty {
            VStack(spacing: 0) {
                Divider()
                DisclosureGroup(isExpanded: $showAgents) {
                    ScrollView {
                        LazyVStack(spacing: 3) {
                            ForEach(agents) { pane in agentRow(pane) }
                        }
                    }.frame(height: min(158, CGFloat(agents.count) * 72))
                } label: {
                    Text("Agents  \(agents.count)").font(.headline).frame(minHeight: 40)
                }
            }
        }
    }

    private func agentRow(_ pane: SharedPane) -> some View {
        Button {
            session.select(pane.id)
            browsing = false
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(pane.agent ?? pane.panelName).fontWeight(.semibold).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(pane.stateLabel).font(.caption.weight(.medium)).lineLimit(2).multilineTextAlignment(.trailing)
                        .foregroundStyle(Color(hex: activityColor(pane.stateLabel)))
                }
                Text(pane.agent == pane.panelName ? pane.space : [pane.space, pane.panelName].joined(separator: " · "))
                    .lineLimit(1).truncationMode(.middle)
                    .font(.caption).foregroundStyle(Color(hex: palette.muted))
            }.padding(10).contentShape(Rectangle())
                .background(pane.id == session.selected ? Color(hex: palette.selected) : .clear, in: RoundedRectangle(cornerRadius: 12))
        }.buttonStyle(.plain)
    }

    private func activityColor(_ state: String) -> Int {
        switch state {
        case "Needs action": palette.amber
        case "Working": palette.accent
        case "Done": palette.green
        default: palette.muted
        }
    }

    private func visit(_ pane: SharedPane) {
        session.select(pane.id)
        browsing = false
        foldedTabs.remove(pane.sameTabID)
        collapsed.remove(pane.group)
    }

    @ViewBuilder private func addAction(_ pane: SharedPane) -> some View {
        if pane.panelKinds?.isEmpty == false {
            Button("New Panel or Tab…", systemImage: "plus") { visit(pane); adding = pane }
        }
    }

    @ViewBuilder private func panelActions(_ pane: SharedPane) -> some View {
        Button("View Panel", systemImage: "rectangle") { visit(pane) }
        addAction(pane)
        if pane.closeAllowed == true {
            Button("Close Panel…", systemImage: "xmark.rectangle", role: .destructive) {
                browsing = false
                closing = pane
            }.disabled(!session.connected || session.sending)
        }
    }

    @ViewBuilder private func tabRows(_ tab: SharedSpace.Tab) -> some View {
        let first = tab.panes.first
        let legacy = first?.tabID == nil
        let folded = !legacy && foldedTabs.contains(tab.id) && search.isEmpty && !alertsOnly
        if !legacy, let first {
            Button {
                if !foldedTabs.insert(tab.id).inserted { foldedTabs.remove(tab.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: folded ? "chevron.right" : "chevron.down").font(.caption2)
                    Image(systemName: "rectangle.on.rectangle").font(.caption)
                    Text(tab.name).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.leading, 12).frame(minHeight: 40).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Tab, " + tab.name)
            .contextMenu {
                Button("Open Tab", systemImage: "rectangle.on.rectangle") { visit(first) }
                addAction(first)
                if first.tabCloseAllowed == true, search.isEmpty, !alertsOnly {
                    Button("Close Tab…", systemImage: "xmark.rectangle", role: .destructive) {
                        browsing = false
                        closingTab = tab
                    }.disabled(session.sending || !session.connected)
                }
            }
        }
        if !folded {
            ForEach(tab.panes) { pane in
                row(pane).padding(.leading, legacy ? 0 : 20).id(pane.id)
                    .contextMenu { panelActions(pane) }
            }
        }
    }

    private func row(_ pane: SharedPane) -> some View {
        let active = pane.id == session.selected
        return Button {
            session.select(pane.id)
            browsing = false
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                pane.icon(palette, color: active ? palette.accent : palette.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pane.panelName).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text([pane.host, pane.agentSubtitle, pane.input ? nil : "View only"].compactMap { $0 }.joined(separator: " · "))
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

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            panelBody.background(Color(hex: palette.base))
        }
    }

    @ViewBuilder private var panelBody: some View {
        if pane.placeholder == true {
            ContentUnavailableView("Open a panel", systemImage: "plus.rectangle", description: Text("Tap + above to choose a terminal, agent, browser or file."))
        } else if pane.content == nil && (session.previews[pane.id] == nil ||
                                        (pane.scrollback == true && !session.renderTerminal)) {
            // Older hosts and failed mirror captures send plain visible text.
            // It needs the same width-aware rules and wrapping as scrollback.
            GeometryReader { area in
                TerminalTranscript(text: session.text(for: pane.id), palette: palette, claude: pane.isClaude, size: area.size)
                    .id(pane.id)
            }
        } else if pane.content == .preview || pane.content == nil {
            if let data = session.previews[pane.id] {
                PanelImage(id: pane.id, data: data, label: pane.panelName).id(pane.id)
            } else {
                unavailable
            }
        } else if session.text(for: pane.id).isEmpty {
            unavailable
        } else {
            GeometryReader { area in
                ScrollView([.horizontal, .vertical]) {
                    Text(session.text(for: pane.id))
                        .font(.system(area.size.width > 650 ? .body : .footnote, design: .monospaced)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize().padding(16)
                        .frame(minWidth: area.size.width, minHeight: area.size.height, alignment: .topLeading)
                }.defaultScrollAnchor(.topLeading)
                    .scrollDismissesKeyboard(.interactively)
            }
        }
    }

    private var unavailable: some View {
        ContentUnavailableView("Waiting for a preview", systemImage: pane.symbol ?? "rectangle", description:
            Text("Open this panel on your Mac to see its contents here."))
    }

}

private struct PanelInput: View {
    let session: MobileSession
    @Environment(\.palette) private var palette
    let pane: SharedPane
    @Binding var line: String
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            if pane.content != nil {
                HStack {
                    Label("View only", systemImage: "eye").foregroundStyle(Color(hex: palette.muted))
                    if pane.canFocus {
                        Spacer()
                        Button("Show on Mac") { session.send(.focus, to: pane.id) }
                            .disabled(!session.connected || session.sending)
                    }
                }.font(.subheadline).padding(.horizontal, 16).frame(minHeight: 48)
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
                if pane.extendedKeys == true {
                    TerminalKeys(session: session, id: pane.id, line: $line).id(pane.id)
                } else {
                    Button("Esc") { session.send(.escape, to: pane.id) }
                    Button { session.send(.up, to: pane.id) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Up")
                    Button { session.send(.down, to: pane.id) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Down")
                    Button("Return") { session.send(.enter, to: pane.id) }
                    Spacer(minLength: 0)
                }
                if typing {
                    Button { typing = false } label: { Image(systemName: "keyboard.chevron.compact.down") }
                        .accessibilityLabel("Hide keyboard")
                }
            }.buttonStyle(.bordered).font(.subheadline.weight(.medium))
            HStack {
                if pane.filesAllowed == true { MobileAttachment(session: session, id: pane.id) }
                TextField(session.demonstrating ? "Try test, diff or help" : "Send to \(pane.panelName)", text: $line).focused($typing).submitLabel(.send)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(line.isEmpty).accessibilityLabel("Send and press Return")
            }.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
                .background(Color(hex: palette.base), in: RoundedRectangle(cornerRadius: 18))
        }.padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func submit() {
        let sent = line
        guard !sent.isEmpty else { return }
        session.send(.submit, to: pane.id, text: sent) { [binding = $line] in
            if binding.wrappedValue == sent { binding.wrappedValue = "" }
        }
    }
}

/// One-shot modifiers are scoped to the focused panel. Keys never submit the draft.
private struct TerminalKeys: View {
    let session: MobileSession
    let id: String
    @Binding var line: String
    @State private var control = false
    @State private var alt = false
    @State private var shift = false

    @State private var widths: [Int: CGFloat] = [:]
    @State private var viewport: CGFloat = 320
    @State private var selectedPage: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Measure the native buttons, including Dynamic Type and control padding.
    // Break only between keys, even when a modifier menu narrows the strip.
    private var pages: [[Int]] {
        var groups: [[Int]] = [[]]
        var used: CGFloat = 0
        for index in 0..<19 {
            let width = widths[index] ?? 44
            if used > 0, used + width > max(viewport, 1) {
                groups.append([])
                used = 0
            }
            groups[groups.count - 1].append(index)
            used += width + 6
        }
        return groups
    }

    @ViewBuilder private func item(_ index: Int) -> some View {
        switch index {
        case 0: key("Esc", .escape)
        case 1: key("↑", .up, "Up")
        case 2: key("↓", .down, "Down")
        case 3: key("Return", .enter)
        case 4: key("⇥", .tab, "Indent or complete")
        case 5: Button("⇤") { press(.tab, backtab: true) }.accessibilityLabel("Dedent with Shift Tab")
        case 6: key("←", .left, "Left")
        case 7: key("→", .right, "Right")
        case 8: modifier("Ctrl", $control)
        case 9: modifier("Alt", $alt)
        case 10: modifier("Shift", $shift)
        case 11: key("⌫", .backspace, "Backspace")
        case 12: key("Del", .delete)
        case 13: key("Home", .home)
        case 14: key("End", .end)
        case 15: key("PgUp", .pageUp, "Page up")
        case 16: key("PgDn", .pageDown, "Page down")
        case 17: key("Space", .space)
        case 18:
            Button("Send text") {
                let sent = line
                session.send(.paste, to: id, text: sent) { [binding = $line] in
                    if binding.wrappedValue == sent { binding.wrappedValue = "" }
                }
            }.disabled(line.isEmpty).accessibilityLabel("Send draft without Return")
        default: EmptyView()
        }
    }

    var body: some View {
        let groups = pages
        let current = min(selectedPage ?? 0, groups.count - 1)
        let last = current == groups.count - 1
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(groups.indices, id: \.self) { page in
                        HStack(spacing: 6) {
                            ForEach(groups[page], id: \.self) { index in
                                item(index)
                                    .fixedSize()
                                    .onGeometryChange(for: CGFloat.self) { ceil($0.size.width) } action: {
                                        widths[index] = $0
                                    }
                            }
                        }
                        .buttonStyle(.bordered)
                        .containerRelativeFrame(.horizontal, alignment: .leading)
                        .id(page)
                    }
                }.scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $selectedPage, anchor: .leading)
            .onGeometryChange(for: CGFloat.self) { floor($0.size.width) } action: { viewport = $0 }
            .onChange(of: groups.count) { _, count in
                if (selectedPage ?? 0) >= count { selectedPage = count - 1 }
            }

            if groups.count > 1 {
                Button {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) {
                        selectedPage = last ? 0 : current + 1
                    }
                } label: {
                    Image(systemName: last ? "chevron.left" : "chevron.right")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(last ? "First terminal keys" : "More terminal keys")
                .accessibilityValue("Page \(current + 1) of \(groups.count)")
                .accessibilityIdentifier("terminal.keyPage")
            }

            if control || alt || shift {
                Menu {
                    ForEach(TerminalKey.Key.allCases.filter { $0.rawValue.count == 1 }, id: \.self) { letter in
                        Button(letter.rawValue.uppercased()) { press(letter) }
                    }
                    Button("Cancel modifiers") { clear() }
                } label: {
                    Text((control ? "⌃" : "") + (alt ? "⌥" : "") + (shift ? "⇧" : "") + " A–Z")
                        .font(.subheadline.weight(.semibold))
                }.buttonStyle(.borderedProminent)
            }
        }
    }

    private func modifier(_ name: String, _ value: Binding<Bool>) -> some View {
        Button(name) { value.wrappedValue.toggle() }
            .tint(value.wrappedValue ? Color.accentColor : .secondary)
            .accessibilityAddTraits(value.wrappedValue ? .isSelected : [])
    }

    private func key(_ title: String, _ key: TerminalKey.Key, _ hint: String? = nil) -> some View {
        Button(title) { press(key) }.accessibilityLabel(hint ?? title)
    }

    private func press(_ key: TerminalKey.Key, backtab: Bool = false) {
        let stroke = TerminalKey(key: key, control: control, alt: alt, shift: shift || backtab)
        if session.send(.key, to: id, key: stroke) { clear() }
    }

    private func clear() {
        control = false
        alt = false
        shift = false
    }
}

private struct PanelRatios: PreferenceKey {
    static let defaultValue = [String: CGFloat]()
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

/// Keep zoom local to this panel while the next Mac frame arrives.
private struct PanelImage: View {
    let id: String
    let data: Data
    let label: String
    @State private var zoom: CGFloat = 1
    @State private var frame: UIImage?
    @GestureState private var magnification: CGFloat = 1

    var body: some View {
        GeometryReader { area in
            let scale = min(4, max(1, zoom * magnification))
            ScrollView([.horizontal, .vertical]) {
                if let image = frame {
                    let ratio = image.size.width / image.size.height
                    let width = min(area.size.width, area.size.height * ratio) * scale
                    Image(uiImage: image).resizable()
                        .frame(width: width, height: width / ratio)
                        .preference(key: PanelRatios.self, value: [id: ratio])
                        .accessibilityLabel("Live preview of \(label)")
                        .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
                }
            }
            .defaultScrollAnchor(.center)
            .task(id: data) {
                let pixels = await Self.decode(data)
                guard !Task.isCancelled else { return }
                frame = pixels.map { UIImage(cgImage: $0) }
            }
            .simultaneousGesture(MagnifyGesture()
                .updating($magnification) { value, scale, _ in scale = value.magnification }
                .onEnded { zoom = min(4, max(1, zoom * $0.magnification)) })
        }
    }

    // Decode off the UI thread, including decompression. The view keeps
    // its last complete frame while the next preview is being prepared.
    @concurrent private static func decode(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048
        ] as CFDictionary)
    }
}
