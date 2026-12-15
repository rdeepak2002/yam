import SwiftUI
import VisionKit

enum MobileMode: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"
}

extension EnvironmentValues {
    @Entry var palette = Palette.builtIn(.intellij, dark: false)
}

struct ModePicker: View {
    @AppStorage("appearance") private var mode: MobileMode = .system

    var body: some View {
        Picker("Appearance", selection: $mode) {
            ForEach(MobileMode.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
        }
    }
}

@main
struct YAMMobile: App {
    var body: some Scene { WindowGroup { MobileRoot() } }
}

private struct MobileRoot: View {
    @AppStorage("completedIntroduction") private var introduced = false
    @Environment(\.colorScheme) private var system
    @State private var session = MobileSession()
    @Environment(\.scenePhase) private var phase

    @AppStorage("appearance") private var mode: MobileMode = .system

    var body: some View {
        let dark = mode == .system ? system == .dark : mode == .dark
        let palette = Palette.builtIn(session.appearance.style, dark: dark)
        Group {
            if session.paired { Terminals(session: session).id(session.pairingRevision) }
            else if !introduced {
                Introduction(start: { introduced = true }, demo: { session.tryDemo() })
            } else { NavigationStack { PairDevice(session: session, replay: { introduced = false }) } }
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
        .preferredColorScheme(mode == .system ? nil : dark ? .dark : .light)
        .privacySensitive()
        .overlay { if phase != .active { Color(hex: palette.chrome).ignoresSafeArea() } }
    }
}

enum Guide {
    static let tailscale = URL(string: "https://apps.apple.com/app/id1470499037")!
    static let home = URL(string: "https://rdeepak2002.github.io/yam/")!
    static let setup = URL(string: "https://rdeepak2002.github.io/yam/mobile.html#mobile-setup")!
    static let privacy = URL(string: "https://rdeepak2002.github.io/yam/mobile.html#mobile-privacy")!
}

struct PairDevice: View {
    let session: MobileSession
    let replay: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var scanning = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 700 && !type.isAccessibilitySize
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing: 32) {
                            setup
                            Divider()
                            controls
                        }
                    } else {
                        VStack(spacing: 20) {
                            setup
                            controls
                        }
                    }
                }
                .padding(24).frame(maxWidth: wide ? 950 : 508).controlSize(.large)
                .background(.background, in: RoundedRectangle(cornerRadius: 24))
                .padding(area.size.width > 550 ? 24 : 0)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .background(Color(uiColor: .systemGroupedBackground))
        }.navigationTitle("YAM Mobile").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if replay == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
                ToolbarItem(placement: .primaryAction) {
                    Menu { ModePicker() } label: { Label("Appearance", systemImage: "circle.lefthalf.filled") }
                }
            }
            .sheet(isPresented: $scanning) {
                NavigationStack {
                    Scanner { result in
                        scanning = false
                        if let text = result { connect(text) }
                        else { session.warning = "Camera unavailable. Paste the pairing code instead." }
                    }.navigationTitle("Scan YAM Code").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("Cancel") { scanning = false } }
                }
            }
    }

    private var setup: some View {
        VStack(spacing: 18) {
            Image(systemName: "macbook.and.iphone").font(.system(size: 48)).foregroundStyle(.tint)
            Text("Connect to your Mac").font(.title.bold()).multilineTextAlignment(.center)
            Link("Get YAM for Mac ↗", destination: Guide.home)
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                Label("On the same Wi-Fi", systemImage: "wifi").bold()
                Text("Choose Local network on your Mac. No VPN is needed.")
                Label("Away from home", systemImage: "network").bold()
                Text("Install Tailscale on both this device and the Mac. Allow the VPN, sign in to the same tailnet and turn Tailscale on before scanning a Tailscale code.")
                Link("Get Tailscale for iOS ↗", destination: Guide.tailscale).buttonStyle(.bordered)
                Divider()
                Text("In YAM on your Mac, open Settings → Mobile. Choose the network and access, then Start Sharing → Show Pairing Code. Keep the Mac awake with YAM open.")
            }.font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity)
    }

    private var controls: some View {
        VStack(spacing: 16) {
            pairingControls
            Divider()
            if let replay {
                Button("Try Offline Demo") { session.tryDemo() }.buttonStyle(.bordered)
                Button("Replay introduction", action: replay)
            }
            Link("Setup guide ↗", destination: Guide.setup)
            Link("Mobile privacy", destination: Guide.privacy).font(.footnote)
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var pairingControls: some View {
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
    }

    private func connect(_ value: String) {
        if replay == nil { dismiss() }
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
