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
    @AppStorage("systemNotifications") private var notices = false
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
        .onChange(of: notices, initial: true) { _, enabled in
            PanelNotices.shared.select = { session.select($0) }
            PanelNotices.shared.configure(enabled) {
                notices = false
                session.warning = "To get alerts while YAM is connected, allow notifications for YAM in iOS Settings."
            }
        }
        .onChange(of: session.panes) { old, new in
            guard notices, !session.demonstrating else { return }
            let before = Dictionary(old.compactMap { p in p.alert.map { (p.id, $0) } }, uniquingKeysWith: { _, last in last })
            let remaining = Set(new.filter { $0.alert != nil }.map(\.id))
            PanelNotices.shared.clear(before.keys.filter { !remaining.contains($0) })
            guard !old.isEmpty else { return }
            for pane in new where pane.id != session.selected {
                guard let alert = pane.alert, before[pane.id] != alert else { continue }
                PanelNotices.shared.post(pane.id, finished: pane.activity == "Done" || alert.hasSuffix("finished its turn"), sound: true)
            }
        }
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
    static let home = URL(string: "https://rdeepak2002.github.io/yam-site/")!
    static let setup = URL(string: "https://rdeepak2002.github.io/yam-site/mobile.html#mobile-setup")!
    static let privacy = URL(string: "https://rdeepak2002.github.io/yam-site/mobile.html#mobile-privacy")!
}

struct PairDevice: View {
    let session: MobileSession
    let replay: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var scanning = false
    @Environment(\.dynamicTypeSize) private var type

    @State private var manual = false
    @State private var vpn = false
    private var canScan: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 700 && !type.isAccessibilitySize
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing: 44) {
                            setup
                            controls
                        }
                    } else {
                        VStack(spacing: 28) {
                            setup
                            controls
                        }
                    }
                }
                .padding(wide ? 36 : 24)
                .frame(maxWidth: wide ? 900 : 480)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }.scrollDismissesKeyboard(.interactively)
        }
        .navigationTitle("YAM").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                if let replay {
                    Button("Back", action: replay)
                } else { Button("Cancel") { dismiss() } }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if replay != nil { Button("Try Offline Demo") { session.tryDemo() } }
                    Link("Get YAM for Mac", destination: Guide.home)
                    Link("Setup Guide", destination: Guide.setup)
                    Link("Mobile Privacy", destination: Guide.privacy)
                    ModePicker()
                } label: { Label("Settings and help", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Scanner { result in
                    scanning = false
                    if let text = result { connect(text) }
                    else {
                        manual = true
                        session.warning = "Camera unavailable. Paste the pairing code instead."
                    }
                }.navigationTitle("Scan YAM Code").navigationBarTitleDisplayMode(.inline)
                    .toolbar { Button("Cancel") { scanning = false } }
            }
        }
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Pair your Mac").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            #if !YAM_APP_STORE
            Picker("Connection", selection: $vpn) {
                Text("Same Wi-Fi").tag(false)
                Text("Tailscale").tag(true)
            }.pickerStyle(.segmented)
            #endif
            VStack(alignment: .leading, spacing: 12) {
                #if !YAM_APP_STORE
                if vpn {
                    Text("Install Tailscale on both devices, sign in to the same tailnet and turn on the VPN.")
                    Link("Get Tailscale", destination: Guide.tailscale).buttonStyle(.bordered)
                } else {
                    Text("Connect both devices to the same Wi-Fi.")
                }
                #else
                Text("Connect this device and your own Mac to the same Wi-Fi.")
                #endif
                Text("On your Mac, open **YAM → Settings → Mobile**.")
                Text(vpn ? "Choose **Tailscale**, then **Start Sharing** and **Show Pairing Code**."
                         : "Choose **Local network**, then **Start Sharing** and **Show Pairing Code**.")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if canScan && !manual {
                Button { scanning = true } label: {
                    Text("Scan Pairing Code").frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).controlSize(.large)
                Button("Enter code instead") { manual = true }.frame(minHeight: 44)
            } else {
                SecureField("Paste pairing code", text: $code).textFieldStyle(.roundedBorder)
                    .textContentType(.oneTimeCode).textInputAutocapitalization(.never)
                    .autocorrectionDisabled().onSubmit { connect(code) }
                Button { connect(code) } label: { Text("Connect").frame(maxWidth: .infinity) }
                    .disabled(code.isEmpty).buttonStyle(.borderedProminent).controlSize(.large)
                if canScan { Button("Scan instead") { code = ""; manual = false }.frame(minHeight: 44) }
            }
            Text("Keep your Mac awake with YAM open.").font(.footnote).foregroundStyle(.secondary)
        }.multilineTextAlignment(.center).frame(maxWidth: .infinity).fixedSize(horizontal: false, vertical: true)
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
