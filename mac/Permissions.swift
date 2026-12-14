import SwiftUI

struct PermissionGate: View {
    let workspace: Workspace
    @State private var editing: Bool
    @State private var disabled: Set<Permission>
    private let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Permission.chromeID) != nil

    init(workspace: Workspace) {
        self.workspace = workspace
        let settings = workspace.settings
        _disabled = State(initialValue: settings.disabledPermissions ?? [])
        _editing = State(initialValue: settings.disabledPermissions == nil || settings.reviewPermissions == true)
    }

    var body: some View {
        if editing {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Choose what YAM can access").font(.title.bold())
                    Text("All permissions are optional. Leave a switch off to skip that check, even if you previously granted access in macOS.")
                        .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    ForEach(Permission.allCases.filter { $0 != .chrome || installed }) { permission in
                        let enabled = Binding(get: { !disabled.contains(permission) }, set: { value in
                            if value { disabled.remove(permission) } else { disabled.insert(permission) }
                        })
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: enabled) {
                                Label(permission.title, systemImage: permission.icon).fontWeight(.semibold)
                            }.toggleStyle(.switch)
                            Text(permission.reason).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Ink.base, in: RoundedRectangle(cornerRadius: 10))
                    }
                    let access = PanelAccess(disabled: disabled)
                    if let warning = access.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .fontWeight(.semibold).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                            .padding(14).background(Ink.amber.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    }
                    if !access.windows {
                        Text("Screen access and Accessibility work together. YAM skips all three checks when either is off.")
                            .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    if let issue = workspace.error { Text(issue).foregroundStyle(Ink.amber) }
                    HStack {
                        Button("Quit") { NSApp.terminate(nil) }
                        Spacer()
                        Button(access.warning == nil ? "Check Access" : "Continue with Limited Access") {
                            workspace.error = nil
                            var settings = workspace.settings
                            settings.disabledPermissions = disabled
                            settings.reviewPermissions = false
                            workspace.settings = settings
                            if workspace.error == nil { editing = false }
                        }.buttonStyle(.borderedProminent)
                    }
                }.frame(width: 570).padding(.vertical, 55)
            }.defaultScrollAnchor(.center, for: .alignment)
                .foregroundStyle(Ink.text).background(Ink.chrome).ignoresSafeArea()
        } else {
            AccessChecks(workspace: workspace, plan: AccessPlan(chromeInstalled: installed, disabled: disabled)) {
                editing = true
            }
        }
    }
}

struct PrivacyPreferences: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let permissions = AccessPlan(chromeInstalled: BrowserEngine.chrome.installed,
                                         disabled: workspace.settings.disabledPermissions ?? []).required
            ForEach(Permission.allCases) { item in
                HStack {
                    Label(item.title, systemImage: item.icon)
                    Spacer()
                    Text(permissions.contains(item) ? "Enabled" : "Off")
                        .foregroundStyle(permissions.contains(item) ? Ink.green : Ink.muted)
                }
            }
            if let warning = workspace.settings.access.warning {
                Text(warning).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Toggle("Review permissions when YAM next opens", isOn: Binding(
                get: { workspace.settings.reviewPermissions == true },
                set: { workspace.settings.reviewPermissions = $0 }))
            Text("Quit and reopen YAM to change your choices before any panels load. To revoke macOS access, use System Settings → Privacy & Security.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }.padding(5)
    }
}

struct PausedPanel: View {
    @ObservedObject var workspace: Workspace
    let pane: Node
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.raised").font(.largeTitle)
            Text("\(pane.display) is paused").font(.headline).lineLimit(2)
            Text(workspace.settings.access.warning ?? "Review access to restore this panel.")
                .multilineTextAlignment(.center).foregroundStyle(Ink.muted).frame(maxWidth: 310)
            Button("Permission Settings…") { workspace.showSettings(.permissions) }
        }.padding(15)
    }
}

private struct AccessChecks: View {
    let workspace: Workspace
    @State var plan: AccessPlan
    let customize: () -> Void
    @State private var system = SystemCheck.current()
    @State private var rememberVersion = false
    @State private var asking: Permission?
    @State private var started = false
    @State private var launchError: String?

    var body: some View {
        Group {
            if started { WorkspaceView(workspace: workspace) }
            else if plan.checked {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        #if YAM_TEST_DENIAL
                        Text("Setup preview · Simulated system and permissions").foregroundStyle(Ink.amber)
                        #endif
                        Text("Permissions for live panels").font(.system(size: 24, weight: .semibold))
                        Text(system.ready
                             ? "Choose Allow for each permission you selected, or change your choices. You can revoke access in System Settings → Privacy & Security."
                             : "Review macOS compatibility before opening your workspace.")
                            .foregroundStyle(Ink.muted)
                        compatibility
                        ForEach(plan.required) { permission in
                            HStack(spacing: 14) {
                                Image(systemName: permission.icon).font(.title2).frame(width: 26).foregroundStyle(Ink.accent)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(permission.title).fontWeight(.semibold)
                                    Text(permission.reason).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if plan.granted.contains(permission) {
                                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.green)
                                } else if asking == permission { ProgressView().controlSize(.small) }
                                else if plan.requested.contains(permission) {
                                    Button("Open Settings") { permission.openSystemSettings() }
                                } else {
                                    Button("Allow…") { Task { await request(permission) } }.disabled(asking != nil || !system.ready)
                                }
                            }.padding(14).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if plan.required.contains(where: { plan.requested.contains($0) && !plan.granted.contains($0) }) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Already switched on in System Settings?").fontWeight(.semibold)
                                Text("macOS checks this copy of YAM. An older build may have the same name. Add this app in Privacy & Security for each missing permission, then quit and reopen it.")
                                    .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                Button("Show this copy in Finder") {
                                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                                }.buttonStyle(.link).help(Bundle.main.bundlePath)
                            }
                        } else if plan.requiresRelaunch {
                            Text("Reopen YAM to apply Screen Recording access.").foregroundStyle(Ink.muted)
                        }
                        if let launchError { Text(launchError).foregroundStyle(.orange) }
                        HStack {
                            Button("Change Permissions…", action: customize).disabled(asking != nil)
                            Spacer()
                            Button("Quit") { NSApp.terminate(nil) }
                            if plan.requiresRelaunch || !plan.requested.isDisjoint(with: [.screen, .accessibility]) {
                                Button("Relaunch YAM") { relaunch() }.buttonStyle(.borderedProminent)
                            }
                        }
                    }.frame(width: 565).font(.system(size: 13)).foregroundStyle(Ink.text).padding(.vertical, 48)
                }.defaultScrollAnchor(.center, for: .alignment)
            } else { ProgressView("Checking permissions…") }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.chrome).ignoresSafeArea()
        .task {
            #if !YAM_TEST_DENIAL
            if plan.required.contains(.chrome) { await Permission.prepareChrome() }
            #endif
            while !Task.isCancelled && !started {
                var allowed = Set<Permission>()
                #if YAM_TEST_DENIAL
                for permission in plan.required { plan.requesting(permission) }
                #else
                for permission in plan.required where await permission.granted() {
                    allowed.insert(permission)
                }
                #endif
                guard !Task.isCancelled else { return }
                plan.check(allowed)
                if system.ready && plan.ready && asking == nil {
                    started = true
                    workspace.start()
                    return
                }
                if system.ready && plan.requiresRelaunch && plan.required.allSatisfy(allowed.contains) && asking == nil && launchError == nil {
                    relaunch()
                    return
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
    private var compatibility: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(system.ready ? "macOS \(system.version) · Apple silicon" : "macOS compatibility", systemImage: "desktopcomputer")
                    .fontWeight(.medium)
                Spacer()
                if system.tested {
                    Label("Tested with YAM", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.green)
                } else if system.acknowledged {
                    Text("Risk acknowledged").foregroundStyle(Ink.muted)
                }
            }
            if !system.ready {
                Label("YAM hasn’t been tested on macOS \(system.version).", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Ink.amber).fontWeight(.medium)
                Text("Embedded windows, keyboard input and session restore may behave differently on your Mac. YAM has been tested on macOS \(SystemCheck.verified.joined(separator: ", ")).")
                    .foregroundStyle(Ink.text).fixedSize(horizontal: false, vertical: true)
                Toggle("Don’t warn me again for macOS \(system.version)", isOn: $rememberVersion)
                Button {
                    system.accept(remember: rememberVersion)
                } label: {
                    Text("Continue anyway")
                        .fontWeight(.medium).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(Color(hex: 0xB92D38), in: RoundedRectangle(cornerRadius: 6))
                }.buttonStyle(.plain)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .padding(14).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
    }

    private func request(_ permission: Permission) async {
        guard asking == nil else { return }
        asking = permission
        plan.requesting(permission)
        await permission.request()
        asking = nil
    }
    private func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.environment = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("YAM_") }
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, error in
            DispatchQueue.main.async {
                if let error { launchError = error.localizedDescription }
                else { NSApp.terminate(nil) }
            }
        }
    }
}
