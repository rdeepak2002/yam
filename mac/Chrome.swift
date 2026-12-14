import AppKit

@MainActor
enum Chrome {
    static var installed: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Permission.chromeID) != nil }

    private static func run(_ code: String) throws -> NSAppleEventDescriptor {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Permission.chromeID).isEmpty else {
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
                                appPath: source.appPath)
        }
    }

    private static func windowScript(_ window: Int, _ script: String) -> String {
        """
        repeat with win in windows
            if (id of win as integer) is \(window) then
                \(script)
            end if
        end repeat
        error "The Chrome window is no longer available."
        """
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

    enum State {
        case selected(String, String)
        case switched(Int)
        case closed
    }

    static func state(of tab: Int, in window: Int) throws -> State {
        let response = try run(windowScript(window, """
            if (id of active tab of win as integer) is \(tab) then
                return {1, URL of active tab of win, title of active tab of win}
            end if
            set tabIDs to id of tabs of win
            repeat with idx from 1 to count tabIDs
                if ((item idx of tabIDs) as integer) is \(tab) then return {2, id of active tab of win as integer}
            end repeat
            return {0}
            """))
        switch response.atIndex(1)?.int32Value {
        case 1: return .selected(response.atIndex(2)?.stringValue ?? "", response.atIndex(3)?.stringValue ?? "")
        case 2: return .switched(Int(response.atIndex(2)?.int32Value ?? 0))
        default: return .closed
        }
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

    static func open(_ address: String, parent: NSWindow?) async throws -> WindowSource {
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
        let response = try run("""
            set win to make new window
            \(setURL)
            return id of win as integer
            """)
        let id = Int(response.int32Value)
        parent?.orderFrontRegardless()
        for _ in 0..<16 {
            try await Task.sleep(for: .milliseconds(160))
            if var item = try tabs(in: await WindowSource.windows()).first(where: { $0.browserWindow == id }) {
                item.page = address
                return item
            }
        }
        throw AttachError(reason: "Chrome opened but its window could not be matched. Choose the tab in Attach to Workspace.")
    }
}
