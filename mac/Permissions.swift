import AppKit
import CoreServices
import SwiftUI

enum Permission: String, CaseIterable, Identifiable {
    case screen = "Screen & System Audio Recording"
    case accessibility = "Accessibility"
    case chrome = "Automation · Google Chrome"
    var id: Self { self }
    var reason: String {
        switch self {
        case .screen: "Display live windows you attach to panes. YAM requests video frames for those windows and does not record audio."
        case .accessibility: "Fit the selected window to its pane and send it your clicks, drags, scrolls and keyboard shortcuts."
        case .chrome: "Identify and select the Chrome tab you attach, then restore the previous tab on release."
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

    @MainActor func granted() -> Bool {
        switch self {
        case .screen: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted() && CGPreflightPostEventAccess()
        case .chrome: Self.chromeAccess(prompt: false)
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
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        case .chrome:
            if NSRunningApplication.runningApplications(withBundleIdentifier: Self.chromeID).isEmpty,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chromeID) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = false
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
            _ = await Task.detached { Self.chromeAccess(prompt: true) }.value
        }
    }
}

struct PermissionGate: View {
    let workspace: Workspace
    @State private var granted = Set<Permission>()
    @State private var asked = Set<Permission>()
    @State private var asking: Permission?
    @State private var ready = false
    @State private var checked = false

    private var required: [Permission] {
        var result: [Permission] = [.screen, .accessibility]
        if workspace.settings.chromeIntegration == true { result.append(.chrome) }
        return result
    }

    var body: some View {
        Group {
            if ready { WorkspaceView(workspace: workspace) }
            else if checked {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Set up YAM").font(.system(size: 24, weight: .semibold))
                    Text("Allow access in macOS to start the workspace. YAM checks again automatically.")
                        .foregroundStyle(Ink.muted)
                    ForEach(required) { permission in
                        HStack(spacing: 14) {
                            Image(systemName: permission.icon).font(.title2).frame(width: 26).foregroundStyle(Ink.accent)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(permission.rawValue).fontWeight(.semibold)
                                Text(permission.reason).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                            if granted.contains(permission) {
                                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.green)
                            } else if asking == permission { ProgressView().controlSize(.small) }
                            else if asked.contains(permission) {
                                Button("Open Settings") { permission.openSystemSettings() }
                            } else {
                                Button("Allow…") { Task { await request(permission) } }.disabled(asking != nil)
                            }
                        }.padding(14).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
                    }
                    HStack {
                        Text("If macOS requests a restart, relaunch YAM.").foregroundStyle(Ink.muted)
                        Spacer()
                        Button("Quit") { NSApp.terminate(nil) }
                        Button("Relaunch") { relaunch() }
                    }
                }.frame(width: 565).font(.system(size: 13)).foregroundStyle(Ink.text)
            } else { ProgressView("Checking permissions…") }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.chrome).ignoresSafeArea()
        .task {
            while !Task.isCancelled && !ready {
                let allowed = Set(required.filter { $0.granted() })
                if granted != allowed { granted = allowed }
                if required.allSatisfy(allowed.contains) {
                    ready = true
                    workspace.start()
                    return
                }
                checked = true
                if let first = required.first(where: { !allowed.contains($0) && !asked.contains($0) }),
                   asking == nil && NSApp.isActive {
                    await request(first)
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    private func request(_ permission: Permission) async {
        guard asking == nil else { return }
        asking = permission
        asked.insert(permission)
        await permission.request()
        asking = nil
    }
    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("YAM_") }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            if error == nil { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }
    }
}
