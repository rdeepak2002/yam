import SwiftUI

struct PermissionGate: View {
    let workspace: Workspace
    @State private var plan = AccessPlan(chromeInstalled:
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Permission.chromeID) != nil)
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
                        Text("Set up YAM").font(.system(size: 24, weight: .semibold))
                        Text(system.ready
                             ? "Allow the permissions below to open your workspace. YAM checks again automatically."
                             : "Review macOS compatibility before opening your workspace.")
                            .foregroundStyle(Ink.muted)
                        compatibility
                        ForEach(plan.required) { permission in
                            HStack(spacing: 14) {
                                Image(systemName: permission.icon).font(.title2).frame(width: 26).foregroundStyle(Ink.accent)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(permission.rawValue).fontWeight(.semibold)
                                    Text(permission.reason).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer()
                                if plan.granted.contains(permission) {
                                    Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(Ink.green)
                                } else if asking == permission { ProgressView().controlSize(.small) }
                                else if plan.requested.contains(permission) {
                                    Button("Open Settings") { permission.openSystemSettings() }
                                } else {
                                    Button("Allow…") { Task { await request(permission) } }.disabled(asking != nil)
                                }
                            }.padding(14).background(Ink.base, in: RoundedRectangle(cornerRadius: 9))
                        }
                        if let launchError { Text(launchError).foregroundStyle(.orange) }
                        HStack {
                            if plan.requiresRelaunch {
                                Text("Relaunch YAM after allowing Screen Recording.").foregroundStyle(Ink.muted)
                            }
                            Spacer()
                            Button("Quit") { NSApp.terminate(nil) }
                            if plan.requiresRelaunch { Button("Relaunch YAM") { relaunch() }.buttonStyle(.borderedProminent) }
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
                if system.ready, let first = plan.next, asking == nil && NSApp.isActive {
                    // Show the purpose of the request before macOS presents its dialog.
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    if NSApp.isActive && plan.next == first { await request(first) }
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
