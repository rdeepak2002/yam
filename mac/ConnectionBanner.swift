import SwiftUI

struct ConnectionBanner: View {
    let node: Node
    let connection: Connection?
    @State private var retried = false

    var body: some View {
        let phase = connection?.phase ?? "connecting"
        if phase != "ready" {
            HStack(spacing: 10) {
                if phase == "connecting" {
                    ProgressView().controlSize(.small)
                    Text(node.machine == "local" ? "Starting \(node.display)…" : "Connecting to \(node.machine)…")
                } else if phase == "controls" {
                    ProgressView().controlSize(.small)
                    Text(node.machine == "local" ? "Reconnecting agent controls…" : "Reconnecting agent controls on \(node.machine)…")
                } else if phase == "waiting", let connection {
                    Image(systemName: "network.slash").foregroundStyle(Ink.amber)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, connection.delay - Int(context.date.timeIntervalSince(connection.started)))
                        Text("Waiting for \(node.machine) · Retrying in \(remaining)s").monospacedDigit()
                    }
                    Button("Retry now") {
                        let path = Paths.root.appendingPathComponent("retry-" + node.id)
                        retried = FileManager.default.createFile(atPath: path.path, contents: Data())
                    }.disabled(retried)
                } else {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(Ink.amber)
                    Text("\(node.machine) session \(phase). Press Return to reconnect.")
                }
            }
            .font(.system(size: 12)).padding(.vertical, 9).padding(.horizontal, 12)
            .background(Ink.chrome, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Ink.border))
            .padding(10).allowsHitTesting(phase != "controls")
            .onChange(of: phase) { retried = false }
        }
    }
}
