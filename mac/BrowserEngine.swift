import AppKit

enum BrowserEngine: String, Codable, CaseIterable {
    case webKit, chrome, safari, firefox, arc

    var label: String {
        switch self {
        case .webKit: "Built-in WebKit"
        case .chrome: "Google Chrome"
        case .safari: "Safari"
        case .firefox: "Firefox"
        case .arc: "Arc"
        }
    }

    var bundle: String? {
        switch self {
        case .webKit: nil
        case .chrome: Permission.chromeID
        case .safari: "com.apple.Safari"
        case .firefox: "org.mozilla.firefox"
        case .arc: "company.thebrowser.Browser"
        }
    }

    @MainActor var installed: Bool {
        guard let bundle else { return true }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) != nil
    }

    static func matching(_ name: String) -> BrowserEngine? {
        let base = (name.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent
        let candidate = base.lowercased().hasSuffix(".app") ? String(base.dropLast(4)) : base
        return allCases.first { engine in
            guard let bundle = engine.bundle else { return false }
            return [bundle, engine.label, engine.rawValue].contains { $0.caseInsensitiveCompare(candidate) == .orderedSame }
        }
    }
}

/// Launch Services lets the installed browser handle profiles and authentication.
/// Only newly created windows can belong to YAM. A reused window must report
/// the requested address via Accessibility before it is eligible for display.
@MainActor
enum BrowserWindow {
    static func open(_ engine: BrowserEngine, target: URL?, parent: NSWindow?,
                     workspace: Workspace, pane: Node) async throws -> WindowSource {
        guard let bundle = engine.bundle,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
            throw AttachError(reason: "Install \(engine.label) to restore this pane, or choose another browser in Settings.")
        }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        let before = try await WindowSource.windows().filter { $0.bundle == bundle }
        let occupied = Set(workspace.state?.panes.filter { $0.id != pane.id }
            .compactMap { workspace.source(for: $0)?.window } ?? [])
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        try Task.checkCancellation()
        let app: NSRunningApplication
        if let target {
            app = try await NSWorkspace.shared.open([target], withApplicationAt: appURL, configuration: config)
        } else {
            app = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        }
        for attempt in 0..<30 {
            try await Task.sleep(for: .milliseconds(200))
            let candidates = try await WindowSource.windows().filter {
                $0.bundle == bundle && $0.pid == app.processIdentifier && !occupied.contains($0.window)
            }
            let created = candidates.filter { source in !before.contains { $0.window == source.window } }
            let matching = candidates.filter { candidate in
                guard let target else { return false }
                return (try? WindowPlacement(candidate)?.page) == target.absoluteString
            }
            let match: WindowSource?
            if matching.count == 1 { match = matching.first }
            else if created.count == 1 && (target == nil || attempt >= 4) { match = created.first }
            else if target == nil && candidates.count == 1 && attempt >= 4 { match = candidates.first }
            else { match = nil }
            if var item = match {
                try Task.checkCancellation()
                if var lease = SourceLease(item) {
                    lease.launchedApp = !running.contains(app)
                    lease.createdWindow = created.contains { $0.window == item.window }
                    workspace.record(lease, for: pane.id)
                }
                item.page = target?.absoluteString
                if NSApp.isActive { parent?.orderFrontRegardless() }
                return item
            }
        }
        throw AttachError(reason: "Couldn’t identify a separate \(engine.label) window. Open the desired window and use Attach Window.")
    }
}
