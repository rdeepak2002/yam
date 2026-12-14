import SwiftUI
import VisionKit

enum MobileMode: String, CaseIterable {
    case mac = "Match Mac"
    case light = "Light"
    case dark = "Dark"
}

extension EnvironmentValues {
    @Entry var palette = Palette.builtIn(.intellij, dark: false)
}

struct ModePicker: View {
    @AppStorage("appearance") private var mode: MobileMode = .mac

    var body: some View {
        Picker("Appearance", selection: $mode) {
            ForEach(MobileMode.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
        }
    }
}

@main
struct YAMMobile: App {
    @State private var session = MobileSession()
    @Environment(\.scenePhase) private var phase

    @AppStorage("appearance") private var mode: MobileMode = .mac

    var body: some Scene {
        WindowGroup {
            let dark = mode == .mac ? session.appearance.dark : mode == .dark
            let palette = Palette.builtIn(session.appearance.style, dark: dark)
            Group {
                if session.paired { Terminals(session: session) }
                else { NavigationStack { PairDevice(session: session) } }
            }
            .alert("YAM Mobile", isPresented: Binding(get: { session.warning != nil },
                                                      set: { if !$0 { session.warning = nil } })) {
                Button("OK") { session.warning = nil }
            } message: { Text(session.warning ?? "") }
            .onChange(of: phase, initial: true) { _, value in
                if value == .active { session.reconnect() }
                else { session.suspend() }
            }
            .environment(\.palette, palette)
            .tint(Color(hex: palette.accent))
            .preferredColorScheme(dark ? .dark : .light)
            .privacySensitive()
            .overlay { if phase != .active { Color(hex: palette.chrome).ignoresSafeArea() } }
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
                Image(systemName: "macbook.and.iphone").font(.system(size: 64)).foregroundStyle(.tint)
                Text("Pair with your Mac").font(.title.bold())
                Text("Connect both devices to the same Wi-Fi or Tailscale network. On your Mac, open YAM → Settings → Mobile, choose that network and your terminals, then start sharing.")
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
            .toolbar {
                Menu { ModePicker() } label: { Label("Appearance", systemImage: "circle.lefthalf.filled") }
            }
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
