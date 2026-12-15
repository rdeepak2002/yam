import SwiftUI

/// Keep every agent reachable, even in a collapsed space. Retain an
/// unanswered notification if the associated process has already exited.
struct ActivityList: View {
    @ObservedObject var workspace: Workspace
    let state: WorkspaceSnapshot
    let available: CGFloat
    @State private var drag: (origin: CGFloat, height: CGFloat)?
    @AppStorage("agentsCollapsed") private var collapsed = false

    private struct Row: Identifiable {
        let pane: Node
        let name, location: String
        let badge: AnimatedScene.Portrait?
        var height: CGFloat { badge == nil ? AgentListSizing.row : AgentListSizing.portraitRow }
        let status: AgentActivity
        var id: String { pane.id }
    }

    private var rows: [Row] {
        var result = [Row]()
        for space in state.spaces {
            for tab in space.tabs {
                for pane in tab.root.leaves {
                    let agent = workspace.agents[pane.id]
                    guard agent != nil || !pane.message.isEmpty else { continue }
                    let name = pane.label.isEmpty ? agent ?? pane.display : pane.label
                    let subject = tab.name.isEmpty ? pane.display : tab.name
                    let context = subject == name || subject == "Terminal" ? space.name : "\(space.name) · \(subject)"
                    let location = pane.machine == "local" ? context : "\(context) · \(pane.machine)"
                    result.append(Row(pane: pane, name: name, location: location,
                                      badge: workspace.themeRunner.scene?.badges[pane.id],
                                      status: AgentActivity(message: pane.message, category: workspace.agentTasks[pane.id])))
                }
            }
        }
        return result.sorted { $0.status.priority < $1.status.priority }
    }

    var body: some View {
        let items = rows
        let waiting = items.filter { $0.status == .waiting }.count
        let sizing = AgentListSizing(available: available, rows: items.map(\.height))
        let height = sizing.height(drag?.height ?? workspace.agentListHeight)
        if collapsed || items.isEmpty {
            Divider().padding(.horizontal, 6)
        } else {
            resizeHandle(sizing, height: height)
        }
        Button { collapsed.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.caption)
                Text("Agents").fontWeight(.semibold)
                Text("\(items.count)").foregroundStyle(Ink.muted).monospacedDigit()
                Spacer()
                if waiting > 0 {
                    Label("\(waiting)", systemImage: "bell.fill").font(.caption).foregroundStyle(Ink.amber)
                }
            }.padding(.horizontal, 10).frame(height: AgentListSizing.header).contentShape(Rectangle())
        }.buttonStyle(.plain).help(collapsed ? "Show agent activity" : "Hide agent activity")
        if !collapsed {
            if items.isEmpty {
                Text("No active agents").foregroundStyle(Ink.muted).font(.callout)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 27).padding(.bottom, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: AgentListSizing.spacing) {
                        ForEach(items) { item in row(item) }
                    }.padding(.horizontal, 4)
                }.frame(height: height)
            }
        }
    }

    private func resizeHandle(_ sizing: AgentListSizing, height: CGFloat) -> some View {
        SplitDivider(verticalStack: true, onDrag: { delta, finished in
            // The list is anchored at the bottom, so dragging up adds height.
            let origin = drag?.origin ?? height
            let next = sizing.height(origin - delta)
            if finished {
                // A click or a blocked drag should leave auto-fit enabled.
                if next != origin { workspace.agentListHeight = next }
                drag = nil
            } else {
                drag = (origin, next)
            }
        }, reset: {
            workspace.agentListHeight = nil
        }, sidebar: true)
        .accessibilityRepresentation {
            if sizing.maximum > sizing.minimum {
                Slider(value: Binding(get: { height }, set: { workspace.agentListHeight = sizing.height($0) }),
                       in: sizing.minimum...sizing.maximum) { Text("Agents height") }
                    .labelsHidden()
                    .frame(height: AgentListSizing.divider)
                    .accessibilityValue("\(Int(height)) points")
                    .accessibilityAction(named: "Fit automatically") { workspace.agentListHeight = nil }
            }
        }
        .frame(height: AgentListSizing.divider).padding(.horizontal, 6)
        .help("Drag to resize Agents. Double-click to fit automatically.")
    }

    private func row(_ item: Row) -> some View {
        let color: Color = switch item.status {
        case .waiting: Ink.amber
        case .working: Ink.accent
        case .done: Ink.green
        case .idle: Ink.muted
        }
        let message = item.pane.message
        let badge = item.badge
        return Button { workspace.focus(item.id) } label: {
            HStack(spacing: 7) {
                if let badge {
                    ThemePortrait(badge: badge, runner: workspace.themeRunner, size: 42)
                } else {
                    Circle().fill(color).frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(item.name).fontWeight(.medium).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(item.status.rawValue).font(Ink.captionFont).foregroundStyle(color).fixedSize()
                    }
                    if let badge { Text(badge.title).font(Ink.captionFont).foregroundStyle(Ink.accent) }
                    Text(message.isEmpty || item.status == .done ? item.location : message)
                        .font(Ink.captionFont).foregroundStyle(Ink.muted).truncationMode(.middle)
                }.lineLimit(1)
            }.padding(.horizontal, 7).frame(height: item.height)
                .background(item.id == state.pane.id ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .help([item.location, message, item.pane.directory].filter { !$0.isEmpty }.joined(separator: "\n"))
    }
}
