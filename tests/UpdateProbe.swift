import AppKit
import Sparkle

/// Tiny application for the real Sparkle installation test. No YAM data or
/// macOS access permissions are needed to exercise the updater.
@main @MainActor
final class UpdateProbe: NSObject, NSApplicationDelegate, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?
    private let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    private func record(_ value: String) {
        try? value.write(to: folder.appendingPathComponent("status"), atomically: true, encoding: .utf8)
    }

    static func main() {
        let app = NSApplication.shared
        let delegate = UpdateProbe()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "2" {
            record("restarted")
            NSApp.terminate(nil)
            return
        }
        record("checking")
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        controller.updater.automaticallyDownloadsUpdates = true
        controller.updater.checkForUpdatesInBackground()
    }

    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock install: @escaping () -> Void) -> Bool {
        record("installing")
        install()
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let failure = error as NSError
        record("rejected \(failure.domain) \(failure.code)")
        NSApp.terminate(nil)
    }
}
