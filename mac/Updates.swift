#if canImport(Sparkle)
import Sparkle
import SwiftUI

@MainActor
enum Updates {
    static var available: Bool {
        Bundle.main.bundleIdentifier == "dev.yam.workspace" &&
            Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil
    }
    static let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil,
                                                         userDriverDelegate: nil)

    static func addMenuItem(to menu: NSMenu) {
        guard available else { return }
        menu.addItem(withTitle: "Check for Updates…",
                     action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
                     keyEquivalent: "").target = controller
    }
}

struct UpdatePreferences: View {
    private let updater = Updates.controller.updater
    @State private var automatic = Updates.controller.updater.automaticallyChecksForUpdates
    @State private var downloads = Updates.controller.updater.automaticallyDownloadsUpdates

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Software updates", systemImage: "arrow.triangle.2.circlepath").fontWeight(.medium)
            Toggle("Check for updates automatically", isOn: $automatic)
                .onChange(of: automatic) { updater.automaticallyChecksForUpdates = automatic }
            Toggle("Download updates and install on quit", isOn: $downloads)
                .disabled(!automatic)
                .onChange(of: downloads) { updater.automaticallyDownloadsUpdates = downloads }
            Button("Check for Updates…") { Updates.controller.checkForUpdates(nil) }
        }
    }
}
#endif
