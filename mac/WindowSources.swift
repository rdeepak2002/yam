import AppKit
import ScreenCaptureKit
import SwiftUI

extension NSRunningApplication {
    // Apps started directly from a shell can lack a Launch Services timestamp.
    // Use the kernel's process start time so PID reuse cannot inherit a panel.
    var windowLaunchDate: Date? {
        if let launchDate { return launchDate }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(processIdentifier, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_start_tvsec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1e6)
    }
}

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
    var started: Date?
    var id: String { "\(pid)-\(window)-\(tabID ?? 0)" }
    var display: String { title.isEmpty ? application : title }
    var encoded: String { (try? JSONEncoder().encode(self).base64EncodedString()) ?? "" }

    // A command-line GUI has no bundle. ScreenCaptureKit reports an empty
    // identifier and AppKit reports nil. Only accept the original process.
    var owner: NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              (app.bundleIdentifier ?? "") == bundle,
              started == nil || app.windowLaunchDate == started else { return nil }
        return app
    }
    var frame: CGRect? { windowFrame(window, owner: pid) }

    @MainActor private static let icons = NSCache<NSString, NSImage>()
    @MainActor var icon: NSImage? {
        let key = (bundle.isEmpty ? application : bundle) as NSString
        if let cached = Self.icons.object(forKey: key) { return cached }
        guard let image = owner?.icon else { return nil }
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
            let app = NSRunningApplication(processIdentifier: owner.processID)
            return WindowSource(window: item.windowID, pid: owner.processID,
                                application: owner.applicationName, title: item.title ?? "",
                                bundle: owner.bundleIdentifier, tabID: nil, browserWindow: nil,
                                appPath: app?.bundleURL?.path, started: app?.windowLaunchDate)
        }.sorted { $0.application.localizedStandardCompare($1.application) == .orderedAscending }
    }
}

struct AttachError: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

func windowFrame(_ id: CGWindowID, owner: pid_t? = nil) -> CGRect? {
    // A hidden window drops out of the targeted on-screen query. Look up
    // that exact ID in the full list before treating it as a closed document.
    let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
    let entry = info?.first ?? (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]])?
        .first { $0[kCGWindowNumber as String] as? CGWindowID == id }
    guard let entry, owner == nil || entry[kCGWindowOwnerPID as String] as? pid_t == owner,
          let bounds = entry[kCGWindowBounds as String] as? [String: CGFloat],
          let left = bounds["X"], let top = bounds["Y"], let width = bounds["Width"], let height = bounds["Height"]
    else { return nil }
    return CGRect(x: left, y: top, width: width, height: height)
}

struct WindowChooser: View {
    @ObservedObject var workspace: Workspace
    @State private var items = [WindowSource]()
    @State private var hints = [String: String]()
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
                let results = items.filter {
                    query.isEmpty || "\($0.application) \($0.title)".localizedCaseInsensitiveContains(query)
                }
                if loading { ProgressView() }
                else if !error.isEmpty {
                    VStack(spacing: 12) {
                        Text(error).multilineTextAlignment(.center).foregroundStyle(Ink.muted)
                        Button("Try Again") { Task { await load() } }
                    }
                } else if results.isEmpty {
                    ContentUnavailableView(
                        query.isEmpty ? (tabs ? "No available Chrome tabs" : "No available windows") : "No matches",
                        systemImage: "magnifyingglass",
                        description: Text(query.isEmpty ? "Open the page or app, then click Refresh." : "Try a different app or title.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { item in
                                ActionRow(icon: tabs ? "globe" : "macwindow", name: item.display,
                                          hint: hints[item.id] ?? item.application, source: item) {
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
                if !tabs && !operation.contains(":") {
                    Text("Drag a window by its title bar onto the tab strip for a new tab, or below it for a new panel.")
                        .font(.caption).foregroundStyle(Ink.muted)
                }
                Spacer()
                Button("Cancel") { workspace.chooser = nil }.keyboardShortcut(.cancelAction)
            }
        }.padding(20).frame(width: 570, height: 425).background(Ink.chrome)
            .task(id: tabs) { await load() }
    }

    // Compute labels once, before filtering. Never persist a window's position
    // or rely on its order for identity. Chrome enumerates tabs left to right.
    private func duplicateHints(_ sources: [WindowSource]) -> [String: String] {
        let groups = Dictionary(grouping: sources) { [$0.application, $0.display] }
        var labels = [String: String]()
        var counts = [CGWindowID: Int]()
        var numbers = [String: Int]()
        for item in sources where item.tabID != nil {
            counts[item.window, default: 0] += 1
            numbers[item.id] = counts[item.window]
        }
        for group in groups.values where group.count > 1 {
            let windows = Set(group.map(\.window))
            let frames = windows.compactMap { id in windowFrame(id).map { (id, $0) } }
            let ordered = frames.sorted { a, b in
                (a.1.midX, a.1.midY, a.0) < (b.1.midX, b.1.midY, b.0)
            }
            for item in group {
                var hint = item.application
                if windows.count > 1, let index = ordered.firstIndex(where: { $0.0 == item.window }) {
                    if ordered.count == 2 && ordered[0].1.midX != ordered[1].1.midX {
                        hint += index == 0 ? " · Left window" : " · Right window"
                    } else {
                        hint += " · Window \(index + 1)"
                    }
                }
                if let number = numbers[item.id] { hint += " · Tab \(number)" }
                labels[item.id] = hint
            }
        }
        return labels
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
            hints = duplicateHints(items)
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
