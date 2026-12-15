import AppKit

/// Launch applications through Launch Services. Never interpret an agent's
/// requested app name as a path, URL, shell command or command line argument.
@MainActor
enum ApplicationSource {
    private static func appURL(_ name: String, prior: WindowSource?) throws -> URL {
        let system = NSWorkspace.shared
        if let prior {
            guard !prior.bundle.isEmpty else {
                throw AttachError(reason: "Open \(prior.application) again, then choose its window to reconnect.")
            }
            if let path = prior.appPath, let bundle = Bundle(path: path),
               bundle.bundleIdentifier == prior.bundle { return bundle.bundleURL }
            if let url = system.urlForApplication(withBundleIdentifier: prior.bundle) { return url }
            throw AttachError(reason: "Reinstall \(prior.application) to restore this pane.")
        }
        guard !name.contains("/"), !name.isEmpty else { throw AttachError(reason: "Enter an application name.") }
        if let url = system.urlForApplication(withBundleIdentifier: name) { return url }
        let leaf = name.hasSuffix(".app") ? name : name + ".app"
        for folder in ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                       NSHomeDirectory() + "/Applications"] {
            let url = URL(filePath: folder).appendingPathComponent(leaf)
            if Bundle(url: url)?.bundleIdentifier != nil { return url }
        }
        throw AttachError(reason: "Could not find \(name). Install it in Applications or use its bundle ID.")
    }

    // A missing document must never fall through to matching by title. Prefer
    // the last observed document over the original launch file after Save As.
    static func savedFile(_ previous: WindowSource?, launch: Node.Launch?) throws -> URL? {
        guard previous?.document != nil || launch?.file != nil else { return nil }
        let file: URL?
        if let document = previous?.document {
            file = URL(string: document)
        } else {
            file = launch?.file.map { URL(filePath: $0) }
        }
        guard let file, file.isFileURL, FileManager.default.fileExists(atPath: file.path) else {
            throw AttachError(reason: "The saved document has moved. Open it again and choose its window.")
        }
        return file
    }

    static func resolve(_ name: String, previous: WindowSource?, launch: Node.Launch?, occupied: Set<CGWindowID>,
                        canLaunch: () -> Bool, record: (SourceLease) -> Void) async throws -> WindowSource {
        let priorDocument = try savedFile(previous, launch: launch)
        let available = try await WindowSource.windows()
        if let launch, launch.targeted {
            // Never let an expired process selector match a recycled PID,
            // or silently move the pane to a different instance on restore.
            guard previous == nil else {
                throw AttachError(reason: "The selected window closed. Choose another window to reconnect.")
            }
            let bundle = (try? appURL(name, prior: nil)).flatMap { Bundle(url: $0)?.bundleIdentifier }
            let matches = available.filter { source in
                (source.application.caseInsensitiveCompare(name) == .orderedSame ||
                    source.bundle == name || source.bundle == bundle) &&
                (launch.pid == nil || launch.pid == source.pid) &&
                (launch.windowID == nil || launch.windowID == source.window) &&
                (launch.windowTitle == nil || launch.windowTitle == source.title)
            }
            guard matches.count == 1, let selected = matches.first else {
                throw AttachError(reason: matches.isEmpty ? "No matching \(name) window. Check the PID and title." :
                    "Several \(name) windows match. Add --window-title or --window-id.")
            }
            guard !occupied.contains(selected.window) else {
                throw AttachError(reason: "This window is already attached to another panel.")
            }
            return selected
        }
        let fresh = launch?.new == true
        if previous == nil && !fresh && launch?.file == nil && launch?.url == nil {
            let matches = available.filter { $0.application.caseInsensitiveCompare(name) == .orderedSame }
            if matches.count == 1, !occupied.contains(matches[0].window) { return matches[0] }
        }
        let url = try appURL(name, prior: previous)
        guard let bundle = Bundle(url: url)?.bundleIdentifier,
              bundle != Bundle.main.bundleIdentifier, !bundle.hasPrefix("dev.yam.workspace") else {
            throw AttachError(reason: "Choose another application.")
        }
        let windows = available.filter { $0.bundle == bundle }
        func match(_ list: [WindowSource]) -> WindowSource? {
            if let priorDocument {
                let matches = list.filter { source in
                    if let doc = try? WindowPlacement(source)?.document {
                        return URL(string: doc)?.standardizedFileURL == priorDocument.standardizedFileURL
                    }
                    // Blender includes the full path in brackets on macOS.
                    let path = priorDocument.path(percentEncoded: false)
                    return source.title == path || source.title.contains("[\(path)]")
                }
                return matches.count == 1 ? matches.first : nil
            }
            if let previous {
                let exact = list.filter { $0.title == previous.title }
                if exact.count == 1 { return exact.first }
                if !windows.isEmpty { return nil }
            }
            return list.count == 1 ? list.first : nil
        }
        let page = launch?.url.flatMap { URL(string: $0) }
        if !fresh, page == nil, let source = match(windows) {
            guard !occupied.contains(source.window) else {
                throw AttachError(reason: "This window is already attached to another panel. Choose a different window.")
            }
            return source
        }
        let config = NSWorkspace.OpenConfiguration()
        let alreadyRunning = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        // A reopen event sent to an already running app can create a blank
        // document even if its existing window was only temporarily hidden.
        if !fresh && (!windows.isEmpty || !alreadyRunning.isEmpty) && priorDocument == nil && page == nil {
            throw AttachError(reason: "Choose a \(name) window or use --pid, --window-title or --new.")
        }
        guard canLaunch() else { throw CancellationError() }
        config.createsNewApplicationInstance = fresh
        config.activates = false
        config.addsToRecentItems = false
        let app: NSRunningApplication
        if let target = priorDocument ?? page {
            app = try await NSWorkspace.shared.open([target], withApplicationAt: url, configuration: config)
        } else {
            app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
        if fresh && alreadyRunning.contains(app) {
            throw AttachError(reason: "\(name) did not allow a separate instance.")
        }
        for _ in 0..<48 {
            try await Task.sleep(for: .milliseconds(250))
            if app.isTerminated { break }
            // A launching app can publish a titled CGWindow before it has
            // ordered it on screen or exposed an accessibility window. Do
            // not commit that placeholder as a new panel's capture source.
            let list = try await WindowSource.windows(visibleOnly: fresh).filter {
                $0.pid == app.processIdentifier && $0.bundle == bundle && !occupied.contains($0.window)
            }
            let created = list.filter { item in !windows.contains { $0.window == item.window } }
            if let target = match(list) ?? (created.count == 1 ? created.first : nil) {
                if created.contains(where: { $0.window == target.window }), var lease = SourceLease(target) {
                    lease.launchedApp = !alreadyRunning.contains(app)
                    lease.createdWindow = true
                    record(lease)
                }
                return target
            }
        }
        throw AttachError(reason: "Waiting for a usable \(name) window. Finish startup or choose a window.")
    }
}
