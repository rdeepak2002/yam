import AppKit
import ScreenCaptureKit
import SwiftUI

struct WindowSource: Codable, Identifiable, Sendable {
    let window: CGWindowID
    let pid: pid_t
    let application: String
    var title: String
    let bundle: String
    var tabID: Int?
    let browserWindow: Int?
    var appPath: String?
    var document: String?
    var requested: String?
    var page: String?
    var id: String { "\(pid)-\(window)-\(tabID ?? 0)" }
    var display: String { title.isEmpty ? application : title }
    var encoded: String { (try? JSONEncoder().encode(self).base64EncodedString()) ?? "" }

    @MainActor private static let icons = NSCache<NSString, NSImage>()
    @MainActor var icon: NSImage? {
        let key = (bundle.isEmpty ? application : bundle) as NSString
        if let cached = Self.icons.object(forKey: key) { return cached }
        guard let app = NSRunningApplication(processIdentifier: pid),
              app.bundleIdentifier == bundle, let image = app.icon else { return nil }
        Self.icons.setObject(image, forKey: key)
        return image
    }

    static func decode(_ string: String) -> WindowSource? {
        guard let data = Data(base64Encoded: string) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func windows(visibleOnly: Bool = false) async throws -> [WindowSource] {
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return shareable.windows.compactMap { item in
            guard let owner = item.owningApplication,
                  owner.processID != getpid(), !owner.bundleIdentifier.hasPrefix("dev.yam.workspace"),
                  item.windowLayer == 0, item.frame.width >= 100,
                  item.frame.height >= 60, !owner.applicationName.isEmpty,
                  !owner.applicationName.hasPrefix("AutoFill ("),
                  !owner.bundleIdentifier.localizedCaseInsensitiveContains("autofill"),
                  !(item.title ?? "").hasPrefix("AutoFill ("),
                  item.isOnScreen || (!visibleOnly && owner.bundleIdentifier != "com.google.drivefs"),
                  item.isOnScreen || !(item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return WindowSource(window: item.windowID, pid: owner.processID,
                                application: owner.applicationName, title: item.title ?? "",
                                bundle: owner.bundleIdentifier, tabID: nil, browserWindow: nil,
                                appPath: NSRunningApplication(processIdentifier: owner.processID)?.bundleURL?.path)
        }.sorted { $0.application.localizedStandardCompare($1.application) == .orderedAscending }
    }
}

struct AttachError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

func windowFrame(_ id: CGWindowID) -> CGRect? {
    guard let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
          let entry = info.first, let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
          let left = bounds["X"], let top = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"]
    else { return nil }
    return CGRect(x: left, y: top, width: width, height: height)
}

struct WindowChooser: View {
    @ObservedObject var workspace: Workspace
    @State private var items = [WindowSource]()
    @State private var query = ""
    @State private var tabs: Bool
    @State private var error = ""
    @State private var loading = true
    let operation: String
    init(workspace: Workspace, operation: String) {
        self.workspace = workspace
        self.operation = operation
        _tabs = State(initialValue: operation.hasPrefix("chrome:"))
    }
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Attach to Workspace").font(.title3.weight(.semibold))
                Spacer()
                Picker("Source", selection: $tabs) {
                    Text("Windows").tag(false)
                    if workspace.settings.access.chrome { Text("Chrome Tabs").tag(true) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
            }
            TextField("Filter by application or title", text: $query).textFieldStyle(.roundedBorder)
            if !tabs && workspace.settings.access.chrome {
                Text("Choose a visible app window. For a web page such as Google Drive, choose Chrome Tabs.")
                    .font(.callout).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Group {
                if loading { ProgressView() }
                else if !error.isEmpty {
                    VStack(spacing: 12) {
                        Text(error).multilineTextAlignment(.center).foregroundStyle(Ink.muted)
                        Button("Try Again") { Task { await load() } }
                    }
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(items.filter { query.isEmpty || "\($0.application) \($0.title)".localizedCaseInsensitiveContains(query) }) { item in
                                ActionRow(icon: tabs ? "globe" : "macwindow", name: item.display, hint: item.application, source: item) {
                                    if let id = operation.split(separator: ":").dropFirst().first {
                                        workspace.chooser = nil
                                        workspace.send(["--from", String(id), "reattach", item.encoded])
                                    } else { workspace.create(operation, ["window", "--value", item.encoded]) }
                                }
                            }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Button("Refresh") { Task { await load() } }
                Spacer()
                Button("Cancel") { workspace.chooser = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 570, height: 425).background(Ink.chrome)
            .task(id: tabs) { await load() }
    }

    private func load() async {
        error = ""; loading = true
        do {
            guard workspace.settings.access.windows, !tabs || workspace.settings.access.chrome else {
                throw AttachError(reason: "Review permissions in Settings to enable this panel.")
            }
            let mounted = Set(workspace.state?.panes.compactMap { workspace.source(for: $0)?.window } ?? [])
            let windows = try await WindowSource.windows(visibleOnly: !tabs).filter {
                !mounted.contains($0.window) && (workspace.settings.access.chrome || $0.bundle != Permission.chromeID)
            }
            guard !Task.isCancelled else { return }
            if tabs {
                items = try Chrome.tabs(in: windows)
            } else { items = windows }
            if items.isEmpty { error = "No accessible \(tabs ? "Chrome tabs" : "windows") found." }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
