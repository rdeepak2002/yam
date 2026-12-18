import AppKit

/// Borrow a single resizable top-level window. Preserve the original geometry so
/// that detaching never leaves an existing app trapped in the workspace.
@MainActor
final class WindowPlacement {
    private var original: CGRect
    private let element: AXUIElement
    private let id: CGWindowID
    private let journal: WindowJournal?
    private let chromeWindow: Int?
    private static func windows(of pid: pid_t) -> [AXUIElement]? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success
        else { return nil }
        return value as? [AXUIElement]
    }

    var isOnlyWindow: Bool {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              let windows = Self.windows(of: pid), windows.contains(where: { CFEqual($0, element) })
        else { return false }
        if windows.count == 1 { return true }
        // AppKit can leave a stale entry as capture stops. A second query
        // must return this window alone. Never discard a sibling by its role.
        guard let current = Self.windows(of: pid) else { return false }
        return current.count == 1 && CFEqual(current[0], element)
    }
    func matches(_ window: CGWindowID) -> Bool { id == window }
    // A closed document can leave a stale window number behind. Reuse a
    // capture descriptor only while its original AX element still agrees.
    func stillAttached(to source: WindowSource) -> Bool {
        guard id == source.window, let frame = source.frame,
              Self.frame(of: element)?.near(frame) == true else { return false }
        invalidateIfMoved(frame)
        return true
    }
    var isMain: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXMainAttribute as CFString, &value) == .success
            && value as? Bool == true
    }
    private(set) var applied: CGRect?
    private var request: CGRect?
    private var relocation: (target: CGRect, deadline: ContinuousClock.Instant)?
    private static var releases = [CGWindowID: Timer]()
    static var restoring: Bool { !releases.isEmpty }
    private var parking: WindowJournal.Parking?
    let minimum: CGSize
    private var webArea: AXUIElement?
    private func attribute(_ name: String, of node: AXUIElement? = nil) -> String? {
        var item: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node ?? element, name as CFString, &item) == .success else { return nil }
        return item as? String ?? (item as? URL)?.absoluteString
    }
    var title: String? { attribute(kAXTitleAttribute) }

    // A capture can include a sheet that has a separate Window Server ID.
    // An app's focused sheet may belong to another document. Confirm the
    // parent chain before using the sheet's bounds to address pointer events.
    func sheet(for pid: pid_t) throws -> WindowTarget? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        func related(_ node: AXUIElement, _ attribute: String) -> AXUIElement? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, attribute as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        guard let sheet = related(app, kAXFocusedWindowAttribute), !CFEqual(sheet, element),
              attribute(kAXRoleAttribute, of: sheet) == kAXSheetRole else { return nil }
        var parent = related(sheet, kAXParentAttribute)
        for _ in 0..<4 {
            guard let node = parent, attribute(kAXRoleAttribute, of: node) == kAXSheetRole else { break }
            parent = related(node, kAXParentAttribute)
        }
        guard let parent, CFEqual(parent, element) else { return nil }
        guard let target = childWindow(sheet, pid: pid) else {
            throw AttachError(reason: "Use Show Original Window in Pane Settings to respond to this dialog.")
        }
        return target
    }

    // A native menu tracks the actual cursor. On a scaled pane that cursor
    // is over YAM, so AppKit can dismiss the menu instead of choosing a row.
    // Require the same enabled item under the mapped press and release.
    func contextItem(at point: CGPoint, pid: pid_t) -> AXUIElement? {
        guard let menu = children(element).first(where: { attribute(kAXRoleAttribute, of: $0) == kAXMenuRole }),
              let target = childWindow(menu, pid: pid), target.frame.contains(point) else { return nil }
        // AppKit can report a disabled alternate at the same position.
        let matches = children(menu).filter { item in
            var enabled: CFTypeRef?
            return Self.frame(of: item)?.contains(point) == true &&
                attribute(kAXRoleAttribute, of: item) == kAXMenuItemRole &&
                AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabled) == .success &&
                enabled as? Bool == true
        }
        return matches.count == 1 ? matches.first : nil
    }

    private func childWindow(_ child: AXUIElement, pid: pid_t) -> WindowTarget? {
        guard let rect = Self.frame(of: child),
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow, .excludeDesktopElements],
                                                       id) as? [[String: Any]] else { return nil }
        let matches = windows.compactMap { window -> CGWindowID? in
            guard window[kCGWindowOwnerPID as String] as? pid_t == pid,
                  let bounds = window[kCGWindowBounds as String] as? [String: CGFloat],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  frame.near(rect) else { return nil }
            return window[kCGWindowNumber as String] as? CGWindowID
        }
        guard matches.count == 1, let id = matches.first else { return nil }
        return WindowTarget(id: id, frame: rect)
    }

    var isChromeNewTab: Bool {
        ChromeGroup.isNewTab(document: attribute(kAXDocumentAttribute), title: title)
    }

    // Search only this window's browser chrome, never the web page. A
    // process-wide Command-L could reach an unrelated Chrome window.
    @discardableResult
    func selectChromeAddress(selectAll: Bool = false) -> Bool {
        var queue = [(element, false)]
        var fields = [AXUIElement]()
        var index = 0
        while index < min(queue.count, 80) {
            let (node, toolbar) = queue[index]
            index += 1
            let role = attribute(kAXRoleAttribute, of: node)
            if role == "AXTextField", toolbar { fields.append(node) }
            if ["AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup"].contains(role) {
                queue += children(node).map { ($0, toolbar || role == "AXToolbar") }
            }
        }
        guard fields.count == 1, let field = fields.first else { return false }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXFocusedAttribute as CFString, &value) == .success,
              let focused = value as? Bool else { return false }
        if focused { return true }
        guard AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
              AXUIElementCopyAttributeValue(field, kAXFocusedAttribute as CFString, &value) == .success,
              value as? Bool == true else { return false }
        guard selectAll,
              AXUIElementCopyAttributeValue(field, kAXNumberOfCharactersAttribute as CFString, &value) == .success,
              let length = value as? Int, length > 0 else { return true }
        var range = CFRange(location: 0, length: length)
        if let selection = AXValueCreate(.cfRange, &range) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
        }
        return true
    }
    private func children(_ node: AXUIElement) -> [AXUIElement] {
        var value: CFArray?
        guard AXUIElementCopyAttributeValues(node, kAXChildrenAttribute as CFString, 0, 24, &value) == .success
        else { return [] }
        return value as? [AXUIElement] ?? []
    }

    // A browser can acquire extra tabs after launch. Leave those windows
    // intact if the native tab strip reports more than one tab.
    var hasMultipleTabs: Bool {
        var queue = [element]
        var index = 0
        while index < min(queue.count, 72) {
            let node = queue[index]
            index += 1
            let role = attribute(kAXRoleAttribute, of: node)
            if role == "AXTabGroup" {
                let tabs = children(node).filter {
                    attribute(kAXSubroleAttribute, of: $0) == "AXTabButton" ||
                        attribute(kAXRoleAttribute, of: $0) == "AXRadioButton"
                }
                if tabs.count > 1 { return true }
            } else if ["AXWindow", "AXGroup", "AXToolbar", "AXSplitGroup", "AXScrollArea"].contains(role) {
                queue.append(contentsOf: children(node))
            }
        }
        return false
    }
    private func webAreaURL() -> String? {
        if let webArea, let address = attribute(kAXURLAttribute, of: webArea) { return address }
        // Firefox exposes the committed URL on the web area instead of the
        // window. Stop at the outer page and never read form or toolbar text.
        var nodes = [element]
        var index = 0
        while index < nodes.count && index < 72 {
            let node = nodes[index]
            index += 1
            let role = attribute(kAXRoleAttribute, of: node)
            if role == "AXWebArea" {
                webArea = node
                return attribute(kAXURLAttribute, of: node)
            }
            guard ["AXWindow", "AXGroup", "AXScrollArea", "AXSplitGroup", "AXTabGroup", "AXLayoutArea"].contains(role) else { continue }
            nodes.append(contentsOf: children(node))
        }
        return nil
    }
    var page: String? {
        guard let value = attribute(kAXDocumentAttribute) ?? attribute(kAXURLAttribute) ?? webAreaURL(),
              let url = ChromeGroup.safeAddress(value), !url.isEmpty else { return nil }
        return url
    }
    var document: String? {
        guard let path = attribute(kAXDocumentAttribute), let url = URL(string: path), url.isFileURL else { return nil }
        return url.absoluteString
    }

    init?(_ source: WindowSource, pane: String? = nil) throws {
        guard AXIsProcessTrusted(), let frame = source.frame, source.owner != nil else { return nil }
        guard let windows = Self.windows(of: source.pid) else { return nil }
        // Never guess which of several similarly positioned documents to move.
        var candidates = windows.filter { window in
            guard let rect = Self.frame(of: window) else { return false }
            return rect.near(frame)
        }
        if candidates.count > 1 {
            candidates = candidates.filter { window in
                var title: CFTypeRef?
                AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title)
                return title as? String == source.title
            }
            guard candidates.count == 1 else {
                throw AttachError(reason: "These \(source.application) windows overlap. Move one window aside, then reconnect.")
            }
        }
        guard candidates.count == 1, let target = candidates.first else { return nil }
        AXUIElementSetMessagingTimeout(target, 0.25)
        var full: CFTypeRef?
        AXUIElementCopyAttributeValue(target, "AXFullScreen" as CFString, &full)
        guard full as? Bool != true else { return nil }
        element = target
        original = frame
        id = source.window
        journal = WindowJournal(source, pane: pane)
        Self.releases.removeValue(forKey: id)?.invalidate()
        // A temporary AX size mismatch is not a minimum. In particular, Chrome
        // often reports its previous size while a native resize is in flight.
        if source.bundle == Permission.chromeID {
            chromeWindow = source.browserWindow ?? Chrome.windowNumber(matching: source)
            minimum = CGSize(width: 500, height: 0)
        } else {
            chromeWindow = nil
            var writable = DarwinBoolean(false)
            let known = AXUIElementIsAttributeSettable(target, kAXSizeAttribute as CFString, &writable) == .success
            minimum = (known && !writable.boolValue) || source.bundle == "com.apple.calculator"
                ? frame.size : .zero
        }
        if let saved = journal?.previous(at: frame) {
            original = saved.original
            applied = saved.applied
            parking = saved.parking
            unpark()
        }
    }

    private func checkpoint() {
        journal?.update(original: original, applied: applied, parking: parking)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var point: CFTypeRef?
        var size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &point) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let point, let size, CFGetTypeID(point) == AXValueGetTypeID(),
              CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(point as! AXValue, .cgPoint, &rect.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &rect.size) else { return nil }
        return rect
    }

    private func move(to origin: CGPoint) {
        var point = origin
        if let position = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
        }
    }

    private func setFrame(_ target: CGRect, from current: CGRect) -> CGRect? {
        // Managed Chrome windows can apply the whole frame in one step.
        if current.size != target.size, let chromeWindow,
           (try? Chrome.fit(chromeWindow, to: target)) != nil { return Self.frame(of: element) }
        if current.origin != target.origin { move(to: target.origin) }
        if current.size != target.size {
            var size = target.size
            if let value = AXValueCreate(.cgSize, &size) {
                AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
            }
        }
        return Self.frame(of: element)
    }

    // Enforce the last frame the app accepted. Comparing against the accepted
    // size also allows for nonresizable windows and native minimum dimensions.
    func invalidateIfMoved(_ current: CGRect) {
        if parking == nil, let applied, !applied.near(current) { request = nil }
    }

    // Preserve deliberate moves made via Show Original Window for detach.
    // Ordinary resizes behind a panel must never change this baseline.
    func endOriginalInteraction() {
        guard let applied, let current = Self.frame(of: element), !current.near(applied) else { return }
        original = current
        self.applied = nil
        checkpoint()
        request = nil
    }

    // A hidden tab still belongs to this workspace. Keep it covered when
    // the workspace moves, without animating it into or out of the Dock.
    func tuckBehind(_ window: NSWindow) {
        guard let primary = NSScreen.screens.first, parking == nil, var rect = applied else { return }
        let origin = CGPoint(x: (window.frame.midX - rect.width / 2).rounded(),
                             y: (primary.frame.height - window.frame.midY - rect.height / 2).rounded())
        guard rect.origin != origin else { return }
        rect.origin = origin
        if let value = AXValueCreate(.cgPoint, &rect.origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
            applied = Self.frame(of: element)
            checkpoint()
            request = nil
        }
    }

    // Only hide an entire application when this window is its sole document.
    // A window without a minimize button may silently ignore AXMinimized.
    func park(_ source: WindowSource) {
        guard parking == nil, matches(source.window), source.frame != nil,
              let app = source.owner, !app.isHidden else { return }
        let key = kAXMinimizedAttribute as CFString
        var value: CFTypeRef?
        let canMinimize = AXUIElementCopyAttributeValue(element, key, &value) == .success
        guard value as? Bool != true else { return }
        if isOnlyWindow {
            let owner = AXUIElementCreateApplication(source.pid)
            AXUIElementSetMessagingTimeout(owner, 0.25)
            let hidden = kAXHiddenAttribute as CFString
            if AXUIElementSetAttributeValue(owner, hidden, kCFBooleanTrue) == .success {
                parking = .application
                checkpoint()
                return
            }
        }
        if canMinimize && AXUIElementSetAttributeValue(element, key, kCFBooleanTrue) == .success {
            parking = .window
            checkpoint()
        }
    }

    func unpark() {
        guard let parking else { return }
        switch parking {
        case .application:
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success else { return }
            let owner = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(owner, 0.25)
            AXUIElementSetAttributeValue(owner, kAXHiddenAttribute as CFString, kCFBooleanFalse)
        case .window:
            AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        self.parking = nil
        checkpoint()
        request = nil
    }

    // Return false only when a move is still in progress and needs another pass.
    func fit(to view: NSView) -> Bool {
        guard let window = view.window, let primary = NSScreen.screens.first,
              view.bounds.width > 100, view.bounds.height > 60 else { return true }
        let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let target = WindowProjection.screenFrame(screen, primary: primary.frame)
        guard parking == nil, request != target, let before = Self.frame(of: element) else { return true }
        defer { checkpoint() }
        Self.releases.removeValue(forKey: id)?.invalidate()
        // AppKit can cancel a move if AXSize arrives before the animation
        // finishes. Confirm the Window Server position before changing size.
        if let relocation, relocation.target == target {
            if let applied, let actual = windowFrame(id), !actual.near(applied),
               ContinuousClock.now < relocation.deadline {
                return false
            }
        } else if chromeWindow == nil, minimum == .zero,
                  before.origin != target.origin, before.size != target.size {
            move(to: target.origin)
            applied = Self.frame(of: element)
            request = nil
            relocation = (target, .now + .milliseconds(500))
            return false
        }
        relocation = nil
        request = target
        applied = setFrame(target, from: before)
        if let rect = applied {
            // The pane may be at a screen edge or part of a nested split
            // whose aggregate minimum is larger than the workspace.
            let outer = WindowProjection.screenFrame(window.frame, primary: primary.frame).insetBy(dx: 6, dy: 6)
            let centered = CGPoint(
                x: max(outer.minX, min(outer.maxX - rect.width, (target.midX - rect.width / 2).rounded())),
                y: max(outer.minY, min(outer.maxY - rect.height, (target.midY - rect.height / 2).rounded())))
            guard rect.origin != centered else { return true }
            move(to: centered)
            applied = Self.frame(of: element)
        }
        return true
    }

    func restore(geometry: Bool = true) {
        unpark()
        journal?.update(original: original, applied: nil, parking: nil)
        relocation = nil
        guard geometry, let applied, let current = Self.frame(of: element), current.near(applied) else { return }
        request = nil
        self.applied = nil
        if let primary = NSScreen.screens.first {
            let screens = NSScreen.screens.map { WindowProjection.screenFrame($0.visibleFrame, primary: primary.frame) }
            original = WindowProjection.reachable(original, on: screens)
        }
        guard let result = setFrame(original, from: current), !result.near(original),
              chromeWindow == nil, current.size != original.size, current.origin != original.origin else { return }

        // The resize can supersede the move. Correct that one remaining
        // offset once the animation finishes, unless someone moved or
        // reattached this window in the meantime.
        let timer = Timer(timeInterval: 0.45, repeats: false) { [self] _ in
            MainActor.assumeIsolated {
                Self.releases[id] = nil
                guard let live = windowFrame(id), live.near(result),
                      Self.frame(of: element)?.near(live) == true else { return }
                _ = setFrame(original, from: live)
            }
        }
        Self.releases[id] = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    func requestClose() {
        var item: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXCloseButtonAttribute as CFString, &item) == .success,
              let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return }
        AXUIElementPerformAction(item as! AXUIElement, kAXPressAction as CFString)
    }

    func focus(_ source: WindowSource) {
        guard let app = source.owner else { return }
        let owner = AXUIElementCreateApplication(source.pid)
        AXUIElementSetMessagingTimeout(owner, 0.2)
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        NSApp.yieldActivation(to: app)
        _ = app.activate(from: .current, options: [])
        AXUIElementSetAttributeValue(owner, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

extension CGRect {
    func near(_ other: CGRect) -> Bool {
        abs(minX - other.minX) < 2 && abs(minY - other.minY) < 2 &&
            abs(width - other.width) < 2 && abs(height - other.height) < 2
    }
}
