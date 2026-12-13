import AppKit
import ScreenCaptureKit
import SwiftUI

struct WindowSource: Codable, Identifiable, Sendable {
    let window: CGWindowID
    let pid: pid_t
    let application: String
    let title: String
    let bundle: String
    let tabID: Int?
    let browserWindow: Int?
    var appPath: String?
    var document: String?
    var requested: String?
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

    static func windows() async throws -> [WindowSource] {
        let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        return shareable.windows.compactMap { item in
            guard let owner = item.owningApplication,
                  owner.processID != getpid(), item.windowLayer == 0, item.frame.width >= 100,
                  item.frame.height >= 60, !owner.applicationName.isEmpty,
                  !owner.applicationName.hasPrefix("AutoFill ("),
                  !owner.bundleIdentifier.localizedCaseInsensitiveContains("autofill"),
                  !(item.title ?? "").hasPrefix("AutoFill (") else { return nil }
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

@MainActor
enum Chrome {
    private static func run(_ code: String) throws -> NSAppleEventDescriptor {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else {
            throw AttachError(reason: "Open Google Chrome to select a tab.")
        }
        var error: NSDictionary?
        let response = NSAppleScript(source: "tell application id \"com.google.Chrome\"\n\(code)\nend tell")?
            .executeAndReturnError(&error)
        if let error {
            throw AttachError(reason: error[NSAppleScript.errorMessage] as? String ?? "Chrome automation unavailable.")
        }
        guard let response else { throw AttachError(reason: "Chrome did not return a tab.") }
        return response
    }

    static func tabs(in sources: [WindowSource]) throws -> [WindowSource] {
        let result = try run("""
            set collected to {}
            repeat with win in windows
                set winID to id of win
                set winRect to bounds of win
                set winName to title of active tab of win
                set tabIDs to id of tabs of win
                set tabNames to title of tabs of win
                repeat with idx from 1 to count tabIDs
                    set end of collected to {winID, winRect, winName, item idx of tabIDs, item idx of tabNames}
                end repeat
            end repeat
            return collected
            """)
        guard result.numberOfItems > 0 else { return [] }
        let candidates = sources.filter { $0.bundle == "com.google.Chrome" }
        return (1...result.numberOfItems).compactMap { index in
            guard let row = result.atIndex(index), let rect = row.atIndex(2),
                  let browserID = row.atIndex(1)?.int32Value, let tabID = row.atIndex(4)?.int32Value,
                  let title = row.atIndex(5)?.stringValue, browserID != 0, tabID != 0 else { return nil }
            let origin = CGPoint(x: Int(rect.atIndex(1)?.int32Value ?? 0), y: Int(rect.atIndex(2)?.int32Value ?? 0))
            let current = row.atIndex(3)?.stringValue ?? ""
            let matches = candidates.filter { candidate in
                guard let frame = windowFrame(candidate.window) else { return false }
                return abs(frame.minX - origin.x) < 3 && abs(frame.minY - origin.y) < 3
            }
            guard let source = matches.first(where: { $0.title.contains(current) }) ?? (matches.count == 1 ? matches[0] : nil)
            else { return nil }
            return WindowSource(window: source.window, pid: source.pid, application: "Chrome",
                                title: title, bundle: source.bundle, tabID: Int(tabID), browserWindow: Int(browserID))
        }
    }

    static func select(_ id: Int, in window: Int, onlyIf active: Int? = nil) throws -> Int {
        let result = try run("""
            set win to first window whose id is \(window)
            set previousTab to id of active tab of win
            if \(active ?? 0) is not 0 and previousTab is not \(active ?? 0) then return previousTab
            set tabIDs to id of tabs of win
            repeat with idx from 1 to count tabIDs
                if (item idx of tabIDs) is \(id) then
                    set active tab index of win to idx
                    return previousTab
                end if
            end repeat
            error "The selected tab is no longer in its original Chrome window."
            """)
        return Int(result.int32Value)
    }

    static func current(in window: Int) throws -> Int {
        Int(try run("return id of active tab of (first window whose id is \(window))").int32Value)
    }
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
    @State private var tabs = false
    @State private var error = ""
    @State private var loading = true
    let operation: String
    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text("Attach to Workspace").font(.title3.weight(.semibold))
                Spacer()
                Picker("Source", selection: $tabs) {
                    Text("Windows").tag(false)
                    Text("Chrome Tabs").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 210)
            }
            TextField("Filter by application or title", text: $query).textFieldStyle(.roundedBorder)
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
                                    workspace.create(operation, ["window", "--value", item.encoded, "--name", item.display])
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
            let windows = try await WindowSource.windows()
            guard !Task.isCancelled else { return }
            if tabs {
                items = try Chrome.tabs(in: windows)
                if Permission.chrome.granted() { workspace.settings.chromeIntegration = true }
            } else { items = windows }
            if items.isEmpty { error = "No accessible \(tabs ? "Chrome tabs" : "windows") found." }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
