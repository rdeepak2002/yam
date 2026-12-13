import SwiftUI

struct PermissionGate: View {
    let workspace: Workspace
    @State private var plan = AccessPlan(chromeInstalled:
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: Permission.chromeID) != nil)
    @State private var asking: Permission?
    @State private var started = false
    @State private var launchError: String?

    var body: some View {
        Group {
            if started { WorkspaceView(workspace: workspace) }
            else if plan.checked {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Set up YAM").font(.system(size: 24, weight: .semibold))
                    Text("Allow access in macOS to start the workspace. YAM checks again automatically.")
                        .foregroundStyle(Ink.muted)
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
                                VStack {
                                    Button("Open Settings") { permission.openSystemSettings() }
                                    if permission == .chrome {
                                        Button("Retry") { Task { await request(permission) } }.disabled(asking != nil)
                                    }
                                }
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
                }.frame(width: 565).font(.system(size: 13)).foregroundStyle(Ink.text)
            } else { ProgressView("Checking permissions…") }
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Ink.chrome).ignoresSafeArea()
        .task {
            while !Task.isCancelled && !started {
                var allowed = Set<Permission>()
                for permission in plan.required where await permission.granted() {
                    allowed.insert(permission)
                }
                guard !Task.isCancelled else { return }
                #if YAM_TEST_DENIAL
                // Exercise setup without changing the developer's actual macOS grants.
                allowed.removeAll()
                for permission in plan.required { plan.requesting(permission) }
                #endif
                plan.check(allowed)
                if plan.ready && asking == nil {
                    started = true
                    workspace.start()
                    return
                }
                if plan.requiresRelaunch && plan.required.allSatisfy(allowed.contains) && asking == nil && launchError == nil {
                    relaunch()
                    return
                }
                if let first = plan.next, asking == nil && NSApp.isActive {
                    // Show the purpose of the request before macOS presents its dialog.
                    do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                    if NSApp.isActive && plan.next == first { await request(first) }
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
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
