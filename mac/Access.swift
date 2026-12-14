import AppKit
import CoreServices

enum Permission: String, CaseIterable, Identifiable {
    case screen = "Screen & System Audio Recording"
    case accessibility = "Accessibility"
    case chrome = "Automation · Google Chrome"
    var id: Self { self }
    var reason: String {
        switch self {
        case .screen: "macOS grants screen access. YAM uses it to list windows and show a live view of the ones you attach. YAM doesn’t save a video or capture audio."
        case .accessibility: "macOS allows control of other apps. YAM uses this to fit attached windows to their panels and send your clicks, drags and keystrokes to the app you’re using."
        case .chrome: "This lets YAM control Chrome, including reading open tab titles and URLs. YAM uses them to list tabs, display the one you choose and reopen saved pages. Chrome may start in the background."
        }
    }
    var settingsID: String {
        switch self {
        case .screen: "ScreenCapture"
        case .accessibility: "Accessibility"
        case .chrome: "Automation"
        }
    }
    var icon: String {
        switch self {
        case .screen: "rectangle.on.rectangle"
        case .accessibility: "cursorarrow.motionlines"
        case .chrome: "globe"
        }
    }

    static let chromeID = "com.google.Chrome"
    static func chromeAccess(prompt: Bool) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: chromeID)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, prompt) == noErr
    }

    @MainActor static func prepareChrome() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: chromeID).isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chromeID) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.arguments = ["--no-startup-window"]
        _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    @MainActor func granted() async -> Bool {
        switch self {
        case .screen: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted() && CGPreflightPostEventAccess()
        case .chrome: await Task.detached { Self.chromeAccess(prompt: false) }.value
        }
    }
    @MainActor func openSystemSettings() {
        let path = "x-apple.systempreferences:com.apple.preference.security?Privacy_" + settingsID
        if let url = URL(string: path) { NSWorkspace.shared.open(url) }
    }
    @MainActor func request() async {
        switch self {
        case .screen:
            _ = CGRequestScreenCaptureAccess()
        case .accessibility:
            if AXIsProcessTrusted() {
                _ = CGRequestPostEventAccess()
            } else {
                let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
            }
        case .chrome:
            await Self.prepareChrome()
            _ = await Task.detached { Self.chromeAccess(prompt: true) }.value
        }
    }
}


/// Only a fresh process with capture access at first preflight can restore panes.
struct AccessPlan: Equatable {
    let required: [Permission]
    private(set) var granted: Set<Permission> = []
    private(set) var requested: Set<Permission> = []
    private(set) var requiresRelaunch = false
    private(set) var checked = false

    init(chromeInstalled: Bool) {
        required = chromeInstalled ? [.screen, .accessibility, .chrome] : [.screen, .accessibility]
    }

    mutating func check(_ allowed: Set<Permission>) {
        checked = true
        granted = allowed
        if !allowed.contains(.screen) { requiresRelaunch = true }
    }

    mutating func requesting(_ permission: Permission) {
        requested.insert(permission)
    }

    var next: Permission? {
        required.first { !granted.contains($0) && !requested.contains($0) }
    }

    var ready: Bool {
        checked && !requiresRelaunch && required.allSatisfy(granted.contains)
    }
}

/// The bundle enforces the deployment target. Newer versions still need an
/// explicit decision until a live Mac has exercised the window and input APIs.
struct SystemCheck {
    static let verified = ["26.5.2"]
    static let preference = "acknowledgedMacOSVersion"
    let version: String
    let tested: Bool
    var acknowledged: Bool
    var ready: Bool { tested || acknowledged }

    init(version: String, testedVersions: [String] = Self.verified, previous: String?) {
        self.version = version
        tested = testedVersions.contains(version)
        acknowledged = previous == version
    }

    static func current() -> Self {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let version = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        #if YAM_TEST_DENIAL
        return SystemCheck(version: "26.6.0", previous: UserDefaults.standard.string(forKey: preference))
        #else
        return SystemCheck(version: version, previous: UserDefaults.standard.string(forKey: preference))
        #endif
    }

    mutating func accept(remember: Bool) {
        acknowledged = true
        if remember { UserDefaults.standard.set(version, forKey: Self.preference) }
    }
}
