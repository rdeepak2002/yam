import AppKit

@MainActor
enum Chrome {
    private static func run(_ code: String) throws -> NSAppleEventDescriptor {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Permission.chromeID).isEmpty else {
            throw AttachError(reason: "Open Google Chrome to select a tab.")
        }
        var error: NSDictionary?
        let response = NSAppleScript(source: "with timeout of 3 seconds\ntell application id \"com.google.Chrome\"\n\(code)\nend tell\nend timeout")?
            .executeAndReturnError(&error)
        if let error {
            throw AttachError(reason: error[NSAppleScript.errorMessage] as? String ?? "Chrome automation unavailable.")
        }
        guard let response else { throw AttachError(reason: "Chrome did not return a tab.") }
        return response
    }

    private static func coordinate(_ rect: NSAppleEventDescriptor, _ index: Int) -> CGFloat {
        CGFloat(rect.atIndex(index)?.int32Value ?? 0)
    }

    static func tabs(in sources: [WindowSource]) throws -> [WindowSource] {
        let result = try run("""
            set collected to {}
            repeat with win in windows
                if (count of tabs of win) > 0 and (mode of win as text) is not "incognito" then
                    set winID to id of win as integer
                    set winRect to bounds of win
                    set winName to title of active tab of win
                    set tabIDs to id of tabs of win
                    set tabNames to title of tabs of win
                    repeat with idx from 1 to count tabIDs
                        set tabID to (item idx of tabIDs) as integer
                        set end of collected to {winID, winRect, winName, tabID, item idx of tabNames}
                    end repeat
                end if
            end repeat
            return collected
            """)
        guard result.numberOfItems > 0 else { return [] }
        let candidates = sources.filter { $0.bundle == Permission.chromeID }
        let frames = Dictionary(uniqueKeysWithValues: candidates.map { ($0.window, windowFrame($0.window)) })
        return (1...result.numberOfItems).compactMap { index in
            guard let row = result.atIndex(index), let rect = row.atIndex(2),
                  let browserID = row.atIndex(1)?.int32Value, let tabID = row.atIndex(4)?.int32Value,
                  let title = row.atIndex(5)?.stringValue, browserID != 0, tabID != 0 else { return nil }
            let current = row.atIndex(3)?.stringValue ?? ""
            let matches = candidates.filter { candidate in
                guard let frame = frames[candidate.window] ?? nil else { return false }
                return abs(frame.minX - coordinate(rect, 1)) < 4 && abs(frame.minY - coordinate(rect, 2)) < 4
                    && abs(frame.maxX - coordinate(rect, 3)) < 4 && abs(frame.maxY - coordinate(rect, 4)) < 4
            }
            let titled = matches.filter { !$0.title.isEmpty && !current.isEmpty && $0.title.contains(current) }
            let unique = matches.count == 1 ? matches : titled
            guard unique.count == 1, let source = unique.first else { return nil }
            return WindowSource(window: source.window, pid: source.pid, application: "Google Chrome",
                                title: title, bundle: source.bundle, tabID: Int(tabID), browserWindow: Int(browserID),
                                appPath: source.appPath, started: source.started)
        }
    }

    // Whole-window attachments do not carry a Chrome tab ID. Only borrow
    // the bounds API when exactly one browser window matches this frame.
    static func windowNumber(matching source: WindowSource) -> Int? {
        guard let frame = source.frame, let windows = try? run("""
            set results to {}
            repeat with win in windows
                set end of results to {id of win as integer, bounds of win}
            end repeat
            return results
            """), windows.numberOfItems > 0 else { return nil }
        let matches = (1...windows.numberOfItems).compactMap { index -> Int? in
            guard let row = windows.atIndex(index), let rect = row.atIndex(2),
                  let number = row.atIndex(1)?.int32Value,
                  abs(frame.minX - coordinate(rect, 1)) < 4, abs(frame.minY - coordinate(rect, 2)) < 4,
                  abs(frame.maxX - coordinate(rect, 3)) < 4, abs(frame.maxY - coordinate(rect, 4)) < 4
            else { return nil }
            return Int(number)
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func windowScript(_ window: Int, _ script: String) -> String {
        """
        set win to window id \(window)
        \(script)
        """
    }

    private static func setBounds(_ rect: CGRect) -> String {
        "set bounds of win to {\(Int(rect.minX)), \(Int(rect.minY)), \(Int(rect.maxX)), \(Int(rect.maxY))}"
    }

    /// Reuse the exact window ID and the same bounds operation as at launch.
    static func fit(_ window: Int, to rect: CGRect) throws {
        _ = try run(windowScript(window, setBounds(rect)))
    }

    static func select(_ id: Int, in window: Int, onlyIf active: Int? = nil) throws -> Int {
        let result = try run(windowScript(window, """
            set previousTab to id of active tab of win as integer
            if \(active ?? 0) is not 0 and previousTab is not \(active ?? 0) then return previousTab
            set tabIDs to id of tabs of win
            repeat with idx from 1 to count tabIDs
                if ((item idx of tabIDs) as integer) is \(id) then
                    set active tab index of win to idx
                    return previousTab
                end if
            end repeat
            error "The selected tab is no longer in its original Chrome window."
            """))
        return Int(result.int32Value)
    }

    struct Snapshot {
        let active: Int
        let url: String
        let title: String
        let order: [Int]
    }

    /// Ask for IDs in one batch. Only read the address of the displayed page.
    static func snapshot(in window: Int) throws -> Snapshot {
        let response = try run(windowScript(window, """
            set page to active tab of win
            return {id of page as integer, URL of page, title of page, id of tabs of win}
            """))
        guard let ids = response.atIndex(4), ids.numberOfItems > 0,
              let selected = response.atIndex(1)?.int32Value, selected > 0 else {
            throw AttachError(reason: "No active Chrome tab.")
        }
        let order = (1...ids.numberOfItems).compactMap { ids.atIndex($0)?.stringValue.flatMap(Int.init) }
        guard order.contains(Int(selected)) else { throw AttachError(reason: "Chrome switched windows. Try again.") }
        return Snapshot(active: Int(selected), url: response.atIndex(2)?.stringValue ?? "",
                        title: response.atIndex(3)?.stringValue ?? "", order: order)
    }

    static func add(_ address: String, in window: Int, before next: Int?) throws -> Int {
        let properties = address.isEmpty ? "" : " with properties {URL:\(try literal(address))}"
        let location = next.map { "at before tab id \($0) of win" } ?? "at end of tabs of win"
        let response = try run(windowScript(window, """
            set createdPage to make new tab \(location)\(properties)
            return id of createdPage as integer
            """))
        guard response.int32Value > 0 else { throw AttachError(reason: "Chrome could not create a tab.") }
        return Int(response.int32Value)
    }

    /// Never close a whole Chrome window. Even a dedicated window can acquire
    /// unrelated tabs while the user works.
    static func close(_ id: Int, in window: Int) throws {
        guard id > 0 else { return }
        _ = try run(windowScript(window, """
            set tabIDs to id of tabs of win
            repeat with idx from 1 to count tabIDs
                if ((item idx of tabIDs) as integer) is \(id) then
                    close tab id \(id) of win
                    return true
                end if
            end repeat
            return false
            """))
    }

    private static func literal(_ address: String) throws -> String {
        guard let page = URL(string: address), ["http","https"].contains(page.scheme?.lowercased()),
              page.host != nil, page.user == nil, page.password == nil else {
            throw AttachError(reason: "Enter an HTTP or HTTPS address without credentials.")
        }
        return "\"" + page.absoluteString.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func navigate(_ address: String, tab: Int, in window: Int) throws {
        _ = try run(windowScript(window, """
            if (id of active tab of win as integer) is not \(tab) then error "Select the attached Chrome tab first."
            set URL of active tab of win to \(try literal(address))
            return true
            """))
    }

    private static func nativeWindows() -> Set<CGWindowID> {
        let windows = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let pid = NSRunningApplication.runningApplications(withBundleIdentifier: Permission.chromeID).first?.processIdentifier
        return Set(windows.compactMap {
            guard let pid, $0[kCGWindowOwnerPID as String] as? pid_t == pid,
                  $0[kCGWindowLayer as String] as? Int == 0 else { return nil }
            return $0[kCGWindowNumber as String] as? CGWindowID
        })
    }

    static func open(_ address: String, in view: NSView) async throws -> WindowSource {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Permission.chromeID) else {
            throw AttachError(reason: "Install Google Chrome to use Chrome panes or select WebKit in Settings.")
        }
        if NSRunningApplication.runningApplications(withBundleIdentifier: Permission.chromeID).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.arguments = ["--no-startup-window"]
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        let setURL = address.isEmpty ? "" : "set URL of active tab of win to \(try literal(address))"
        try Task.checkCancellation()
        // Record the native window set before launching. Existing Chrome
        // windows can have identical titles and occupy the same rectangle.
        let before = nativeWindows()
        guard let parent = view.window else { throw CancellationError() }
        let frame = parent.convertToScreen(view.convert(view.bounds, to: nil))
        let top = (NSScreen.screens.first?.frame.height ?? 0) - frame.maxY
        let bounds = frame.width > 0 ? setBounds(CGRect(x: frame.minX, y: top, width: frame.width, height: frame.height)) : ""
        let response = try run("""
            set win to make new window
            \(bounds)
            \(setURL)
            return {id of win as integer, id of active tab of win as integer, bounds of win}
            """)
        let id = Int(response.atIndex(1)?.int32Value ?? 0)
        let createdID = Int(response.atIndex(2)?.int32Value ?? 0)
        guard id > 0, createdID > 0 else { throw AttachError(reason: "Chrome returned an invalid tab.") }
        var connected = false
        defer { if !connected { try? close(createdID, in: id) } }
        if !NSApp.isHidden && !parent.isMiniaturized { parent.orderFrontRegardless() }
        guard let rect = response.atIndex(3) else { throw AttachError(reason: "Missing Chrome window frame.") }
        let target = CGRect(x: coordinate(rect, 1), y: coordinate(rect, 2),
                            width: coordinate(rect, 3) - coordinate(rect, 1),
                            height: coordinate(rect, 4) - coordinate(rect, 2))
        for _ in 0..<12 {
            try Task.checkCancellation()
            let fresh = nativeWindows().subtracting(before)
            let matches = fresh.filter { windowFrame($0)?.near(target) == true }
            if matches.count == 1, let window = matches.first,
               let app = NSRunningApplication.runningApplications(withBundleIdentifier: Permission.chromeID).first {
                connected = true
                return WindowSource(window: window, pid: app.processIdentifier, application: "Google Chrome",
                                    title: "Google Chrome", bundle: Permission.chromeID, tabID: createdID,
                                    browserWindow: id, appPath: app.bundleURL?.path, page: address, started: app.windowLaunchDate)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw AttachError(reason: "Chrome opened but its window could not be matched. Choose the tab in Attach to Workspace.")
    }
}
