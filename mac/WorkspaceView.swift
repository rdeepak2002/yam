import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @State private var sidebarWidth: CGFloat = 222
    @State private var originalWidth: CGFloat?
    @State private var showHelp = false
    @State private var query = ""

    var body: some View {
        VStack(spacing: 0) {
            if let state = workspace.state {
                titleBar(state)
                HStack(spacing: 0) {
                    activityBar(state)
                    if let name = workspace.sidebar {
                        sidebar(name, state).frame(width: sidebarWidth)
                        Color.clear.frame(width: 5).contentShape(Rectangle())
                            .onHover { inside in
                                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                            }
                            .gesture(DragGesture(coordinateSpace: .global).onChanged { drag in
                                if originalWidth == nil { originalWidth = sidebarWidth }
                                sidebarWidth = min(440, max(160, (originalWidth ?? 222) + drag.translation.width))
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
                    .background(Ink.base).clipShape(RoundedRectangle(cornerRadius: 7))
                    .padding(.trailing, 7)
                }
                statusBar(state)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .background(Ink.chrome).foregroundStyle(Ink.text)
        .font(.system(size: 13)).ignoresSafeArea().preferredColorScheme(.dark)
        .sheet(isPresented: Binding(get: { workspace.chooser != nil }, set: { if !$0 { workspace.chooser = nil } })) {
            if let operation = workspace.chooser, operation.hasPrefix("attach-") {
                WindowChooser(workspace: workspace, operation: String(operation.dropFirst(7)))
            } else {
                PresetSheet(workspace: workspace, operation: workspace.chooser ?? "split")
            }
        }
        .sheet(isPresented: $workspace.searching) { switcher }
        .sheet(isPresented: $showHelp) { shortcuts }
        .sheet(isPresented: $workspace.settingsOpen) { SettingsSheet(workspace: workspace) }
        .alert("YAM", isPresented: Binding(get: { workspace.error != nil }, set: { _ in workspace.error = nil })) {
            Button("OK") { workspace.error = nil }
        } message: { Text(workspace.error ?? "") }
    }

    private func titleBar(_ state: WorkspaceSnapshot) -> some View {
        HStack(spacing: 7) {
            ProjectMark(space: state.space, index: state.spaces.firstIndex { $0.id == state.active } ?? 0)
            Menu {
                ForEach(state.spaces) { space in
                    Button(space.name) { workspace.focus(space.id) }
                }
                Divider()
                Button("New Space…") { workspace.chooser = "space" }
                Button("Rename Space…") { workspace.rename(state.space.id, state.space.name) }
            } label: {
                Text(state.space.name).fontWeight(.medium).lineLimit(1)
            }.menuStyle(.borderlessButton).fixedSize()
            Rectangle().fill(Ink.border).frame(width: 1, height: 18).padding(.horizontal, 6)
            Image(systemName: "folder").foregroundStyle(Ink.muted)
            Text((state.pane.directory as NSString).abbreviatingWithTildeInPath)
                .lineLimit(1).truncationMode(.head).foregroundStyle(Ink.muted)
            Spacer(minLength: 0)
            ToolButton("plus", "New Pane…", size: 30) { workspace.chooser = "split" }
            ToolButton("magnifyingglass", "Search Spaces and Panes  ⌘P", size: 30) { workspace.searching = true }
            ToolButton("bell", "Notifications", size: 30, selected: workspace.sidebar == "Notifications") {
                workspace.toggle("Notifications")
            }.overlay(alignment: .topTrailing) {
                if !state.attention.isEmpty { Circle().fill(Ink.amber).frame(width: 7, height: 7).padding(3) }
            }
            ToolButton("keyboard", "Keyboard Shortcuts", size: 30) { showHelp = true }
            ToolButton("gearshape", "Settings  ⌘,", size: 30) { workspace.settingsOpen = true }
        }
        .padding(.leading, 83).padding(.trailing, 11).frame(height: 44)
        .background(DragRegion())
    }

    private func activityBar(_ state: WorkspaceSnapshot) -> some View {
        VStack(spacing: 6) {
            ToolButton("square.grid.2x2", "Spaces", size: 33, selected: workspace.sidebar == "Spaces") {
                workspace.toggle("Spaces")
            }
            ToolButton("desktopcomputer", "Machines", size: 33, selected: workspace.sidebar == "Machines") {
                workspace.toggle("Machines")
            }
            ToolButton("globe", "Open Browser", size: 33) { workspace.create("split", ["browser"]) }
            ToolButton("macwindow.badge.plus", "Attach Window or Chrome Tab", size: 33) { workspace.chooser = "attach-split" }
            Spacer()
            ToolButton("terminal", "New Terminal Tab  ⌘T", size: 33) { workspace.create("tab") }
            ToolButton("sidebar.left", "Toggle Sidebar  ⌘B", size: 33) {
                workspace.sidebar = workspace.sidebar == nil ? "Spaces" : nil
            }
        }.frame(width: 44).padding(.vertical, 3)
    }

    private func sidebar(_ name: String, _ state: WorkspaceSnapshot) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                Text(name).fontWeight(.semibold)
                Spacer()
                if name != "Notifications" {
                    ToolButton("plus", name == "Spaces" ? "New Space…" : "SSH Session…") {
                        workspace.chooser = name == "Spaces" ? "space" : "remote"
                    }
                }
                ToolButton("minus", "Hide \(name)") { workspace.sidebar = nil }
            }.frame(height: 35).padding(.leading, 8).padding(.trailing, 3)
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    if name == "Spaces" {
                        ForEach(Array(state.spaces.enumerated()), id: \.element.id) { index, space in
                            SpaceRow(space: space, index: index, workspace: workspace)
                        }
                    } else if name == "Machines" {
                        ForEach(Array(Set(state.panes.map(\.machine))).sorted(), id: \.self) { host in
                            Text(host == "local" ? "Local" : host).fontWeight(.medium).padding(8)
                            ForEach(state.panes.filter { $0.machine == host }) { pane in
                                ActionRow(icon: pane.symbol, name: pane.display, selected: pane.id == state.pane.id) {
                                    workspace.focus(pane.id)
                                }
                            }
                        }
                        ActionRow(icon: "plus", name: "Connect via SSH…") { workspace.chooser = "remote" }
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
                }.frame(height: min(160, CGFloat(workspace.agents.count) * 29 + 7))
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
                                PaneSymbol(icon: zoomed ? state.pane.symbol : tab.symbol, source: (zoomed ? state.pane : tab.root).appSource)
                                    .foregroundStyle(selected ? Ink.accent : Ink.muted)
                                Text(zoomed ? state.pane.display : tab.display).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
                                    .foregroundStyle(selected ? Ink.text : Ink.muted)
                                if workspace.modifier == .option && index < 9 {
                                    Text("⌥\(index + 1)").font(.system(size: 11)).foregroundStyle(Ink.accent)
                                } else {
                                    ToolButton("xmark", zoomed ? "Close Pane" : "Close Tab", size: 20) {
                                        workspace.close(zoomed ? state.pane.id : tab.id)
                                    }
                                }
                            }.fixedSize().padding(.leading, 13).padding(.trailing, 6).frame(height: 36)
                                .background(selected ? Ink.chrome : .clear)
                                .overlay(alignment: .bottom) { if selected { Ink.blue.frame(height: 2) } }
                                .contentShape(Rectangle()).onTapGesture { workspace.focus(tab.id) }
                                .contextMenu {
                                    Button("Rename Tab…") { workspace.rename(tab.id, tab.name) }
                                    Button("Close Tab") { workspace.close(tab.id) }
                                }.id(tab.id)
                        }
                        ToolButton("plus", "New Tab  ⌘T", size: 26) {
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
            ToolButton("ellipsis", "Open Preset…") { workspace.chooser = "tab" }.padding(.trailing, 5)
        }.frame(height: 36).overlay(alignment: .bottom) { Ink.border.frame(height: 0.5) }
    }

    private func statusBar(_ state: WorkspaceSnapshot) -> some View {
        HStack(spacing: 8) {
            Text(state.space.name)
            Image(systemName: "chevron.right").font(.system(size: 9))
            if !state.tab.name.isEmpty && state.tab.name != state.pane.display {
                Text(state.tab.name)
                Image(systemName: "chevron.right").font(.system(size: 9))
            }
            Text(state.pane.display)
            Spacer()
            Text("\(state.tab.root.leaves.count) \(state.tab.root.leaves.count == 1 ? "pane" : "panes")")
            Divider().frame(height: 12)
            Image(systemName: state.pane.machine == "local" ? "laptopcomputer" : "network")
            Text(state.pane.machine == "local" ? "Local" : state.pane.machine)
        }.lineLimit(1).font(.system(size: 11)).foregroundStyle(Ink.muted)
            .padding(.horizontal, 15).frame(height: 25)
    }

    private var switcher: some View {
        VStack {
            TextField("Search spaces, sessions and folders", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack {
                    ForEach(workspace.state?.panes.filter {
                        query.isEmpty || "\($0.display) \($0.directory) \($0.machine)".localizedCaseInsensitiveContains(query)
                    } ?? []) { pane in
                        ActionRow(icon: pane.symbol, name: pane.display, hint: pane.machine) {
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
            ForEach(["⌘1–9   Switch space", "⌥1–9   Switch tab", "⌘[  /  ⌘]   Previous / next pane", "⌘N   New space",
                     "⌘T   New tab", "⌘D   Split right", "⇧⌘D   Split down", "⌥ + creation shortcut   Choose preset",
                     "⌘↩   Zoom pane", "⌘P   Search sessions", "⌘W   Close pane", "⌘B   Toggle sidebar"], id: \.self) {
                Text($0)
            }
            Button("Done") { showHelp = false }.keyboardShortcut(.defaultAction)
        }.frame(width: 300, alignment: .leading).padding(24)
    }
}

struct SpaceRow: View {
    let space: Space
    let index: Int
    @ObservedObject var workspace: Workspace
    @State private var expanded = true
    var selected: Bool { workspace.state?.active == space.id }
    var body: some View {
        VStack(spacing: 1) {
            HStack(spacing: 6) {
                Button { expanded.toggle() } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium)).frame(width: 12, height: 24)
                }.buttonStyle(.plain)
                ProjectMark(space: space, index: index)
                Text(space.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Spacer(minLength: 0)
                if workspace.modifier == .command && index < 9 {
                    Text("⌘\(index + 1)").font(.system(size: 11)).foregroundStyle(Ink.accent)
                }
            }.padding(.horizontal, 6).frame(height: 33).contentShape(Rectangle())
                .onTapGesture { workspace.focus(space.id); expanded = true }
                .contextMenu {
                    Button("Rename Space…") { workspace.rename(space.id, space.name) }
                    Button("Close Space") { workspace.close(space.id) }
                }
            if expanded {
                ForEach(space.tabs) { tab in
                    let pending = tab.root.leaves.contains { !$0.message.isEmpty }
                    ActionRow(icon: tab.symbol, name: tab.display,
                              hint: tab.root.leaves.count > 1 ? "\(tab.root.leaves.count)" : "",
                              selected: selected && tab.id == space.active, color: pending ? Ink.amber : Ink.muted, source: tab.root.appSource) {
                        workspace.focus(tab.id)
                    }.padding(.leading, 19)
                }
            }
        }
    }
}
