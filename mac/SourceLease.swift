import AppKit

/// The Mac, never an agent-provided pane value, records which resources it
/// created. A receipt can outlive the UI after a crash but not a PID reuse.
struct SourceLease: Codable, Equatable {
    let pid: pid_t
    let started: Date
    let bundle: String
    let window: CGWindowID
    let browserWindow: Int?
    var group: ChromeGroup?
    var launchedApp = false
    var createdWindow = false

    @MainActor init?(_ source: WindowSource) {
        guard let app = source.owner, let date = app.windowLaunchDate else { return nil }
        pid = source.pid
        started = date
        bundle = source.bundle
        window = source.window
        browserWindow = source.browserWindow
    }

    @MainActor var owner: NSRunningApplication? {
        guard let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
              (app.bundleIdentifier ?? "") == bundle, app.windowLaunchDate == started,
              windowFrame(window, owner: pid) != nil else { return nil }
        return app
    }

    func matches(_ source: WindowSource) -> Bool {
        pid == source.pid && bundle == source.bundle && window == source.window &&
            (source.started == nil || started == source.started)
    }

    @MainActor func close(placement attached: WindowPlacement? = nil) {
        guard let app = owner else { return }
        if let browserWindow, bundle == Permission.chromeID {
            for page in group?.pages.reversed() ?? [] where page.created {
                try? Chrome.close(page.id, in: browserWindow)
            }
            return
        }
        guard createdWindow, bundle != Permission.chromeID else { return }
        let source = WindowSource(window: window, pid: pid, application: app.localizedName ?? "",
                                  title: "", bundle: bundle, tabID: nil, browserWindow: nil)
        let existing = attached?.matches(window) == true ? attached : nil
        guard let placement = existing ?? (try? WindowPlacement(source)) else { return }
        if BrowserEngine.matching(bundle) != nil && placement.hasMultipleTabs {
            placement.restore()
            return
        }
        if launchedApp && placement.isOnlyWindow {
            _ = app.terminate()
        } else {
            placement.requestClose()
        }
    }
}
