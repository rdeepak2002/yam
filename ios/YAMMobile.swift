import SwiftUI
import VisionKit

@main
struct YAMMobile: App {
    @State private var session = MobileSession()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if session.paired { Terminals(session: session) }
                else { PairDevice(session: session) }
            }
            .alert("YAM Mobile", isPresented: Binding(get: { session.warning != nil },
                                                      set: { if !$0 { session.warning = nil } })) {
                Button("OK") { session.warning = nil }
            } message: { Text(session.warning ?? "") }
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { session.reconnect() }
                else { session.suspend() }
            }
            .privacySensitive()
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
        }
    }
}

private struct PairDevice: View {
    let session: MobileSession
    @State private var code = ""
    @State private var scanning = false

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "macbook.and.iphone").font(.system(size: 64)).foregroundStyle(.blue)
                Text("Pair with your Mac").font(.title.bold())
                Text("On the same Wi-Fi network, open YAM → Settings → Mobile. Select your terminals and start sharing.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
                    Button { scanning = true } label: {
                        Label("Scan Pairing Code", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Divider()
                }
                SecureField("Paste pairing code", text: $code).textFieldStyle(.roundedBorder)
                    .textContentType(.oneTimeCode).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit { connect(code) }
                Button("Connect") { connect(code) }.disabled(code.isEmpty).buttonStyle(.bordered)
                Text("Pair only with a Mac you trust. Stop sharing on the Mac to revoke access.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(28).padding(.top, 45).controlSize(.large)
        }.navigationTitle("YAM Mobile").navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $scanning) {
                NavigationStack {
                    Scanner { result in
                        scanning = false
                        if let result { connect(result) }
                        else { session.warning = "Camera unavailable. Paste the pairing code instead." }
                    }.navigationTitle("Scan YAM Code").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Cancel") { scanning = false } }
                }
            }
    }

    private func connect(_ value: String) {
        session.pair(value)
        code = ""
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let finish: (String?) -> Void
    func makeCoordinator() -> Delegate { Delegate(finish) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let view = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                             recognizesMultipleItems: false)
        view.delegate = context.coordinator
        Task { @MainActor in
            do { try view.startScanning() }
            catch { context.coordinator.complete(nil) }
        }
        return view
    }
    func updateUIViewController(_ view: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ view: DataScannerViewController, coordinator: Delegate) {
        view.stopScanning()
    }
    @MainActor final class Delegate: NSObject, DataScannerViewControllerDelegate {
        private var finish: ((String?) -> Void)?
        init(_ finish: @escaping (String?) -> Void) { self.finish = finish }
        func complete(_ value: String?) { finish?(value); finish = nil }
        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(code) in items {
                if let text = code.payloadStringValue, Pairing(code: text) != nil { complete(text) }
            }
        }
    }
}

private struct Terminals: View {
    @Bindable var session: MobileSession
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                Label(session.status, systemImage: session.connected ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath")
                    .foregroundStyle(session.connected ? Color.green : .orange)
                if !session.connected {
                    Text("Keep YAM running. If sharing was restarted, forget this Mac and pair again.").font(.footnote)
                    Button("Retry Now") { session.reconnect() }
                }
            }
            ForEach(session.panes) { pane in
                Button {
                    session.output = ""
                    session.selected = pane.id
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: pane.alert == nil ? "terminal" : "bell.badge.fill")
                            .foregroundStyle(pane.alert == nil ? Color.blue : .orange)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(pane.name).font(.headline)
                            Text("\(pane.space) · \(pane.machine)").font(.subheadline).foregroundStyle(.secondary)
                            if let alert = pane.alert { Text(alert).foregroundStyle(.orange) }
                            Text([pane.agent, pane.phase.capitalized, pane.input ? "Interactive" : "View only"]
                                .compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }.navigationTitle("Terminals")
            .navigationDestination(item: $session.selected) { id in TerminalDetail(session: session, id: id) }
            .toolbar {
                Button("Forget Mac") { confirm = true }
            }
            .confirmationDialog("Remove this pairing?", isPresented: $confirm) {
                Button("Forget Mac", role: .destructive) { session.forget() }
            }
    }
}

private struct TerminalDetail: View {
    let session: MobileSession
    let id: String
    @State private var line = ""
    private var pane: SharedPane? { session.panes.first { $0.id == id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(pane?.machine ?? "") · \(session.connected ? pane?.phase.capitalized ?? "" : session.status)")
                .font(.subheadline).foregroundStyle(.secondary).padding(.horizontal)
            if let alert = pane?.alert { Text(alert).foregroundStyle(.orange).padding(.horizontal) }
            ScrollView {
                Text(session.output.isEmpty ? "Waiting for terminal…" : session.output)
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true).padding(12)
            }.defaultScrollAnchor(.bottomLeading)
                .background(Color(uiColor: .secondarySystemBackground))
            if pane?.input == true {
                controls.disabled(!session.connected || session.sending).padding(.horizontal)
            } else {
                Text("View only · Enable input in YAM on the Mac.").font(.footnote).padding()
            }
        }.navigationTitle(pane?.name ?? "Terminal").navigationBarTitleDisplayMode(.inline)
    }

    private var controls: some View {
        VStack {
            HStack {
                Button("Esc") { session.send(.escape) }
                Button { session.send(.up) } label: { Image(systemName: "arrow.up") }.accessibilityLabel("Up")
                Button { session.send(.down) } label: { Image(systemName: "arrow.down") }.accessibilityLabel("Down")
                Button("Return") { session.send(.enter) }
                Spacer()
                Button { session.send(.focus) } label: { Image(systemName: "macwindow") }.accessibilityLabel("Focus on Mac")
            }.buttonStyle(.bordered)
            HStack {
                TextField("Send to terminal", text: $line).textFieldStyle(.roundedBorder)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
                Button(action: submit) { Image(systemName: "arrow.up.circle.fill").font(.title) }
                    .disabled(line.isEmpty).accessibilityLabel("Send and press Return")
            }
        }
    }

    private func submit() {
        guard !line.isEmpty else { return }
        session.send(.submit, text: line)
        line = ""
    }
}
