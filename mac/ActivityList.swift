import SwiftUI

/// Keep pending actions reachable when their space is collapsed or the
/// agent has exited. Each session appears once, with pending work first.
struct ActivityList: View {
    @ObservedObject var workspace: Workspace
    let state: WorkspaceSnapshot

    var body: some View {
        let pending = state.attention
        let running = state.panes.filter { workspace.agents[$0.id] != nil && $0.message.isEmpty }
        if !pending.isEmpty || !running.isEmpty {
            let requests = pending.isEmpty ? 0 : 34 + pending.count * 49
            let agents = running.isEmpty ? 0 : 34 + running.count * 31
            let height = CGFloat(min(205, requests + agents + 5))
            Divider().padding(.horizontal, 6)
            ScrollView {
                VStack(spacing: 3) {
                    group("Needs attention", pending, alert: true)
                    group("Agents", running, alert: false)
                }.padding(.horizontal, 4)
            }
            .frame(height: height)
        }
    }

    @ViewBuilder private func group(_ title: String, _ panes: [Node], alert: Bool) -> some View {
        if !panes.isEmpty {
            HStack {
                Text(title).fontWeight(.semibold)
                Spacer()
                Text(String(panes.count)).foregroundStyle(alert ? Ink.amber : Ink.muted)
            }.padding(.horizontal, 6).frame(height: 31)
            ForEach(panes) { pane in
                let name = pane.label.isEmpty ? workspace.agents[pane.id] ?? pane.display : pane.label
                Button {
                    workspace.focus(pane.id)
                } label: {
                    HStack(spacing: 7) {
                        if let badge = workspace.themeRunner.scene?.badges[pane.id] {
                            badge.0.resizable().scaledToFill().frame(width: 26, height: 26)
                                .clipped().help(badge.1).accessibilityLabel(badge.1)
                        } else {
                            Image(systemName: alert ? "bell.fill" : "sparkles")
                                .foregroundStyle(alert ? Ink.amber : Ink.green).frame(width: 15)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(name).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 2)
                                Text(ProjectKey(pane).label).lineLimit(1).font(.caption).foregroundStyle(Ink.muted)
                            }
                            if alert {
                                Text(pane.message).font(.callout).lineLimit(1).foregroundStyle(Ink.muted)
                            }
                        }
                    }.padding(.horizontal, 7).frame(height: alert ? 46 : 28)
                        .background(pane.id == state.pane.id ? Ink.selected : .clear, in: RoundedRectangle(cornerRadius: 5))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .help(alert ? pane.message + "\nGo to this pane and clear the notification" : pane.directory)
            }
        }
    }
}
