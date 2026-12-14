import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var originalWidth: CGFloat?
    @State private var showHelp = false
    @State private var query = ""

    private var minimumSize: CGSize {
        guard let state = workspace.state else { return .zero }
        let tree = workspace.zoom == nil ? state.tab.root : state.pane
        let gutter: CGFloat = workspace.sidebar == nil ? 14 : 19 + workspace.sidebarWidth
        return CGSize(width: gutter + tree.minimumSpan(vertical: false, sizes: workspace.minimums),
                      height: 87 + CGFloat(workspace.themeRunner.scene?.data.height ?? 0) + tree.minimumSpan(vertical: true, sizes: workspace.minimums))
    }

    var body: some View {
        VStack(spacing: 0) {
            if let state = workspace.state {
                titleBar(state)
                animation("top")
                HStack(spacing: 0) {
                    if let name = workspace.sidebar {
                        Group {
                            if name == "Files" || name == "Changes" {
                                ProjectSidebar(workspace: workspace, pane: state.pane, changes: name == "Changes")
                                    .id([name, state.pane.machine, state.pane.directory])
                            } else { sidebar(name, state) }
                        }.frame(width: workspace.sidebarWidth)
                        Color.clear.frame(width: 5).contentShape(Rectangle())
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                                if originalWidth == nil { originalWidth = workspace.sidebarWidth }
                                workspace.sidebarWidth = min(440, max(160, (originalWidth ?? 222) + drag.translation.width))
                            }.onEnded { _ in originalWidth = nil })
                    }
                    VStack(spacing: 0) {
                        tabStrip(state)
                        if let id = workspace.zoom, let leaf = state.tab.root.leaves.first(where: { $0.id == id }) {
                            Pane(node: leaf, workspace: workspace)
                        } else {
                            PaneTree(node: state.tab.root, workspace: workspace).id(state.tab.root.id)
                        }
                    }
                    .background(Ink.base).clipShape(RoundedRectangle(cornerRadius: Ink.codeStyle ? 0 : 7))
                    .overlay(alignment: .top) {
                        if workspace.modifier == .option {
                            tabHints(state.space).padding(.top, 44)
                        }
                    }
                    .padding(.trailing, 7)
                }
                .padding(.bottom, 7).padding(.leading, 7)
                animation("bottom")
            } else {
                ProgressView("Restoring workspace…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Ink.chrome).foregroundStyle(Ink.text)
        .overlay(alignment: .topTrailing) {
            if let item = workspace.banner {
                HStack(spacing: 8) {
                    Button {
                        workspace.focus(item.id)
                        workspace.banner = nil
                    } label: {
                        HStack {
                            Image(systemName: "bell.fill").foregroundStyle(Ink.amber)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.display).fontWeight(.semibold).lineLimit(1)
                                Text(item.message).lineLimit(3)
                            }
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    ToolButton("xmark", "Dismiss Notification") { workspace.banner = nil }
                }.padding(12).frame(width: 330)
                    .background(Ink.chrome, in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Ink.border))
                    .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                    .padding(.top, 48).padding(.trailing, 14)
            }
        }
        .onChange(of: minimumSize, initial: true) { workspace.constrain(to: minimumSize) }
        .font(.system(size: 13)).ignoresSafeArea()
        .sheet(isPresented: Binding(get: { workspace.chooser != nil }, set: { if !$0 { workspace.chooser = nil } })) {
            if let operation = workspace.chooser, operation.hasPrefix("attach-") {
                WindowChooser(workspace: workspace, operation: String(operation.dropFirst(7)))
            } else {
                PresetSheet(workspace: workspace, operation: workspace.chooser ?? "split")
            }
        }
        .sheet(isPresented: $workspace.searching) { switcher }
        .sheet(item: $workspace.projectSearch) { mode in
            if let pane = workspace.state?.pane {
                ProjectSearch(workspace: workspace, key: ProjectKey(pane), mode: mode)
            }
        }
        .sheet(isPresented: $showHelp) { shortcuts }
        .sheet(isPresented: $workspace.settingsOpen) { SettingsSheet(workspace: workspace) }
        .alert("YAM", isPresented: Binding(get: { workspace.error != nil }, set: { _ in workspace.error = nil })) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    @ViewBuilder private func animation(_ placement: String) -> some View {
        if let scene = workspace.themeRunner.scene, scene.data.placement == placement, scene.data.height > 0 {
            SceneView(scene: scene, runner: workspace.themeRunner)
        }
    }

    private func tabHints(_ space: Space) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Switch Tab").font(.system(size: 11, weight: .semibold)).foregroundStyle(Ink.muted)
                .padding(.leading, 8).padding(.vertical, 4)
            ForEach(Array(space.tabs.prefix(9).enumerated()), id: \.element.id) { offset, tab in
                Button { workspace.focus(tab.id) } label: {
                    HStack(spacing: 9) {
                        PaneSymbol(icon: tab.symbol, source: workspace.source(for: tab.root))
                        Text(tab.display).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("⌥\(offset + 1)").font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Ink.accent)
                    }.padding(.horizontal, 9).frame(height: 28)
                        .background(tab.id == space.active ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.padding(6).frame(maxWidth: 310)
            .background(Ink.chrome, in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).stroke(Ink.border))
            .shadow(color: .black.opacity(0.28), radius: 14, y: 4)
    }

    private func titleBar(_ state: WorkspaceSnapshot) -> some View {
        HStack(spacing: 7) {
            ToolButton("sidebar.left", "Toggle Spaces  ⌥⌘B", size: 30, selected: workspace.sidebar == "Spaces") {
                workspace.toggle("Spaces")
            }
            ProjectMark(space: state.space, index: state.spaces.firstIndex { $0.id == state.active } ?? 0)
            Menu {
                ForEach(state.spaces) { space in
                    Button(space.name) { workspace.focus(space.id) }
                }
                Divider()
                Button("New Space…") { workspace.chooser = "space" }
                Button("Rename Space…") { workspace.rename(state.space.id, state.space.name) }
            } label: {
                Text(state.space.name).fontWeight(.medium).lineLimit(1).truncationMode(.tail).frame(maxWidth: 210, alignment: .leading)
            }.menuStyle(.borderlessButton).fixedSize()
            Rectangle().fill(Ink.border).frame(width: 1, height: 18).padding(.horizontal, 6)
            Button { workspace.toggle("Files") } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder")
                    Text((state.pane.directory as NSString).abbreviatingWithTildeInPath)
                        .lineLimit(1).truncationMode(.head)
                }.foregroundStyle(workspace.sidebar == "Files" ? Ink.accent : Ink.muted)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help("Files  ⌘⇧E\n" + state.pane.directory)
            ToolButton("arrow.triangle.branch", "Changes  ⌘⇧G", size: 30, selected: workspace.sidebar == "Changes") {
                workspace.toggle("Changes")
            }
            Spacer(minLength: 0)
            paneMenu(state)
            ToolButton("magnifyingglass", "Search Spaces and Panes  ⌘P", size: 30) { workspace.searching = true }
            ToolButton("bell", "Notifications", size: 30, selected: workspace.sidebar == "Notifications") {
                workspace.toggle("Notifications")
            }.overlay(alignment: .topTrailing) {
                if workspace.settings.notifications != false && !state.attention.isEmpty { Circle().fill(Ink.amber).frame(width: 7, height: 7).padding(3) }
            }
            ToolButton("keyboard", "Keyboard Shortcuts", size: 30) { showHelp = true }
            ToolButton("desktopcomputer", "Machines", size: 30, selected: workspace.sidebar == "Machines") {
                workspace.toggle("Machines")
            }
            ToolButton("gearshape", "Settings  ⌘,", size: 30) { workspace.settingsOpen = true }
        }
        .padding(.leading, 83).padding(.trailing, 11).frame(height: 44)
        .background(DragRegion())
    }

    private func paneMenu(_ state: WorkspaceSnapshot) -> some View {
        Menu {
            Text("Beside \(state.pane.display) in \(state.space.name)")
            Button { workspace.create("split", ["browser"]) } label: {
                Label("Open Browser", systemImage: "globe")
            }
            Button { workspace.chooser = "attach-split" } label: {
                Label("Attach Window or Chrome Tab…", systemImage: "macwindow.badge.plus")
            }
            Divider()
            Button("Split Right    ⌘D") { workspace.create("split") }
            Button("Split Down    ⇧⌘D") { workspace.create("down") }
            Button("Split with Preset…    ⌥⌘D") { workspace.chooser = "split" }
            Divider()
            Button("New Tab    ⌘T") { workspace.create("tab") }
            Button("New Tab with Preset…    ⌥⌘T") { workspace.chooser = "tab" }
        } label: {
            Image(systemName: "plus").font(.system(size: 15)).frame(width: 30, height: 30)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Add to Workspace")
            .help("Add to \(state.space.name) · New Pane  ⌘D · Choose Preset  ⌥⌘D")
    }

    private func sidebar(_ name: String, _ state: WorkspaceSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(name).fontWeight(.semibold)
                Spacer()
                if name != "Notifications" {
                    ToolButton("plus", name == "Spaces" ? "New Space with Preset  ⌥⌘N" : "SSH Session…") {
                        workspace.chooser = name == "Spaces" ? "space" : "remote"
                    }
                }

            }.frame(height: 35).padding(.leading, 8).padding(.trailing, 3)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if name == "Spaces" {
                        ForEach(Array(state.spaces.enumerated()), id: \.element.id) { index, space in
                            SpaceRow(space: space, index: index, workspace: workspace)
                        }
                    } else if name == "Machines" {
                        MachineList(workspace: workspace)
                        ForEach(Array(Set(state.panes.map(\.machine))).sorted(), id: \.self) { host in
                            Text(host == "local" ? "Local" : host).fontWeight(.medium).padding(8)
                            ForEach(state.panes.filter { $0.machine == host }) { pane in
                                ActionRow(icon: pane.symbol, name: pane.display, selected: pane.id == state.pane.id, source: workspace.source(for: pane)) {
                                    workspace.focus(pane.id)
                                }
                            }
                        }
                    } else if state.attention.isEmpty {
                        Text("No pending notifications").foregroundStyle(Ink.muted).padding(8)
                    } else {
                        ForEach(state.attention) { pane in
                            Button { workspace.focus(pane.id) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Label(pane.display, systemImage: pane.symbol)
                                    Text(pane.message).font(.system(size: 12)).foregroundStyle(Ink.amber)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(8)
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(.horizontal, 3).padding(.top, 4)
            }
            if name == "Spaces" && !workspace.agents.isEmpty {
                Divider().padding(.horizontal, 6)
                HStack {
                    Text("Agents").fontWeight(.semibold)
                    Spacer()
                    Text(String(workspace.agents.count)).foregroundStyle(Ink.muted)
                }.padding(.horizontal, 10).frame(height: 36)
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(state.panes.filter { workspace.agents[$0.id] != nil }) { pane in
                            ActionRow(icon: pane.message.isEmpty ? "sparkles" : "bell.fill", name: pane.label.isEmpty ? workspace.agents[pane.id] ?? pane.display : pane.label,
                                      hint: pane.machine == "local" ? "Local" : pane.machine,
                                      color: pane.message.isEmpty ? Ink.green : Ink.amber) { workspace.focus(pane.id) }
                                .help(pane.message.isEmpty ? pane.directory : pane.message)
                        }
                    }.padding(.horizontal, 3)
                }.frame(height: CGFloat(min(6, workspace.agents.count)) * 29 + 7)
            }
        }.frame(maxHeight: .infinity)
    }

    private func tabStrip(_ state: WorkspaceSnapshot) -> some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        ForEach(Array(state.space.tabs.enumerated()), id: \.element.id) { index, tab in
                            let selected = state.space.active == tab.id
                            let zoomed = selected && workspace.zoom != nil
                            HStack(spacing: 6) {
                                PaneSymbol(icon: zoomed ? state.pane.symbol : tab.symbol, source: workspace.source(for: zoomed ? state.pane : tab.root))
                                    .foregroundStyle(selected ? Ink.accent : Ink.muted)
                                Text(zoomed ? state.pane.display : tab.display).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                                    .help(tab.display + (index < 9 ? "  ⌥\(index + 1)" : ""))
                                    .foregroundStyle(selected ? Ink.text : Ink.muted)
                                if workspace.modifier == .option && index < 9 {
                                    Text("⌥\(index + 1)").font(.system(size: 11)).foregroundStyle(Ink.accent)
                                } else {
                                    ToolButton("xmark", zoomed ? "Close Pane  ⌘W" : selected && tab.root.children == nil ? "Close Tab  ⌘W" : "Close Tab", size: 20) {
                                        workspace.close(zoomed ? state.pane.id : tab.id)
                                    }
                                }
                            }.fixedSize().padding(.leading, 13).padding(.trailing, 6).frame(height: 36)
                                .background(Ink.codeStyle ? (selected ? Ink.base : Ink.chrome) : (selected ? Ink.chrome : .clear))
                                .overlay(alignment: Ink.codeStyle ? .top : .bottom) { if selected { Ink.blue.frame(height: 2) } }
                                .overlay(alignment: .trailing) { if Ink.codeStyle { Ink.border.frame(width: 1) } }
                                .contentShape(Rectangle()).onTapGesture { workspace.focus(tab.id) }
                                .contextMenu {
                                    Button("Rename Tab…") { workspace.rename(tab.id, tab.name) }
                                    Button("Close Tab") { workspace.close(tab.id) }
                                }.id(tab.id)
                        }
                        ToolButton("plus", "New Tab  ⌘T\nChoose Preset  ⌥⌘T", size: 26) {
                            if NSEvent.modifierFlags.contains(.option) { workspace.chooser = "tab" }
                            else { workspace.create("tab") }
                        }.padding(.leading, 4)
                    }
                }
                .onChange(of: state.space.active) { proxy.scrollTo(state.space.active) }
            }
            if workspace.zoom != nil {
                Button { workspace.zoom = nil } label: {
                    Label("Restore split", systemImage: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 12)).foregroundStyle(Ink.accent)
                }.buttonStyle(.plain).padding(.horizontal, 6)
            }
            if state.tab.root.children == nil || workspace.zoom != nil {
                MachineLabel(node: state.pane).padding(.horizontal, 8)
                SplitControls(node: state.pane, workspace: workspace)
            } else {
                ToolButton("chevron.left", "Previous Pane  ⌘[") { workspace.nextPane(-1) }
                ToolButton("chevron.right", "Next Pane  ⌘]") { workspace.nextPane(1) }
            }
            Spacer().frame(width: 5)
        }.frame(height: 36).background(Ink.codeStyle ? Ink.chrome : Ink.base).overlay(alignment: .bottom) { Ink.border.frame(height: 0.5) }
    }

    private var switcher: some View {
        VStack {
            TextField("Search spaces, panes, hosts and folders", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack {
                    ForEach(workspace.state?.spaces.filter { !query.isEmpty && $0.name.localizedCaseInsensitiveContains(query) } ?? []) { space in
                        ActionRow(icon: "square.grid.2x2", name: space.name, hint: "Space") {
                            workspace.searching = false
                            query = ""
                            workspace.focus(space.id)
                        }
                    }
                    ForEach(workspace.state?.panes.filter {
                        query.isEmpty || "\($0.display) \($0.directory) \($0.machine)".localizedCaseInsensitiveContains(query)
                    } ?? []) { pane in
                        ActionRow(icon: pane.symbol, name: pane.display, hint: pane.machine, source: workspace.source(for: pane)) {
                            workspace.searching = false; query = ""; workspace.focus(pane.id)
                        }
                    }
                }
            }
            Button("Cancel") { workspace.searching = false }.keyboardShortcut(.cancelAction)
        }.frame(width: 430, height: 320).padding()
    }

    private var shortcuts: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Keyboard Shortcuts").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(["⌘1–9   Switch space", "⌥1–9   Switch tab", "⌘[  /  ⌘]   Previous / next pane", "⌘N   New space",
                     "⌘T   New tab", "⌘D   Split right", "⇧⌘D   Split down", "⌥ + creation shortcut   Choose preset",
                     "⌘↩   Zoom pane", "⌘P   Search spaces and panes", "⌘W   Close pane", "⌥⌘B   Toggle Spaces",
                     "⌘⇧E   Files", "⌘⇧G   Changes", "⌘S   Save file", "⌘F   Find in editor",
                     "⌘⇧F   Find in Files", "⌘⇧O   Go to File", "⇧Tab   Unindent", "⌘B   Go to Declaration",
                     "⌥F7   Find Usages", "⌃Space   Code Completion", "⌃J   Quick Documentation",
                     "⌘Z   Undo", "⇧⌘Z   Redo"], id: \.self) { Text($0) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: 350)
            Button("Done") { showHelp = false }.keyboardShortcut(.defaultAction)
        }.frame(width: 300, alignment: .leading).padding(24)
    }
}

struct SpaceRow: View {
    let space: Space
    let index: Int
    @ObservedObject var workspace: Workspace
    var expanded: Bool { !workspace.collapsed.contains(space.id) }
    var selected: Bool { workspace.state?.active == space.id }
    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 2) {
                Button {
                    if expanded { workspace.collapsed.insert(space.id) }
                    else { workspace.collapsed.remove(space.id) }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 22, height: 31).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel("\(expanded ? "Collapse" : "Expand") \(space.name)")
                Button {
                    workspace.collapsed.remove(space.id)
                    workspace.focus(space.id)
                } label: {
                    HStack(spacing: 6) {
                        ProjectMark(space: space, index: index)
                        Text(space.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                        Spacer(minLength: 0)
                        if workspace.modifier == .command && index < 9 {
                            Text("⌘\(index + 1)").font(.system(size: 11)).foregroundStyle(Ink.accent)
                        }
                    }.frame(height: 33).contentShape(Rectangle())
                }.buttonStyle(.plain).help(space.name + (index < 9 ? "  ⌘\(index + 1)" : ""))
            }.padding(.trailing, 6)
                .contextMenu {
                    Button("Rename Space…") { workspace.rename(space.id, space.name) }
                    Button("Close Space") { workspace.close(space.id) }
                }
            if expanded {
                ForEach(space.tabs) { tab in
                    let pending = tab.root.leaves.contains { !$0.message.isEmpty }
                    ActionRow(icon: tab.symbol, name: tab.display,
                              hint: tab.root.leaves.count > 1 ? "\(tab.root.leaves.count)" : "",
                              selected: selected && tab.id == space.active, color: pending ? Ink.amber : Ink.muted, source: workspace.source(for: tab.root)) {
                        workspace.focus(tab.id)
                    }.padding(.leading, 19)
                }
            }
        }
    }
}
