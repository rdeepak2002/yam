import AppKit

/// Borrow a single resizable top-level window. Preserve the original geometry so
/// that detaching never leaves an existing app trapped in the workspace.
@MainActor
final class WindowPlacement {
    private let original: CGRect
    private let element: AXUIElement
    private let id: CGWindowID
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
    var isMain: Bool {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, kAXMainAttribute as CFString, &value) == .success
            && value as? Bool == true
    }
    private(set) var applied: CGRect?
    private var request: CGRect?
    private var parking: (target: AXUIElement, attribute: CFString)?
    let minimum: CGSize
    private var webArea: AXUIElement?
    private func attribute(_ name: String, of node: AXUIElement? = nil) -> String? {
        var item: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node ?? element, name as CFString, &item) == .success else { return nil }
        return item as? String ?? (item as? URL)?.absoluteString
    }
    var title: String? { attribute(kAXTitleAttribute) }

    // Search only this window's browser chrome, never the web page. A
    // process-wide Command-L could reach an unrelated Chrome window.
    func selectChromeAddress() {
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
        guard fields.count == 1, let field = fields.first else { return }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(field, kAXFocusedAttribute as CFString, &value) == .success,
              value as? Bool == false,
              AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
              AXUIElementCopyAttributeValue(field, kAXNumberOfCharactersAttribute as CFString, &value) == .success,
              let length = value as? Int, length > 0 else { return }
        var range = CFRange(location: 0, length: length)
        if let selection = AXValueCreate(.cfRange, &range) {
            AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection)
        }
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

    init?(_ source: WindowSource) throws {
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

    private func setFrame(_ frame: CGRect) {
        // Use one atomic bounds update for a managed Chrome window. Some
        // versions accept AXPosition but ignore the subsequent AXSize.
        if let chromeWindow, (try? Chrome.fit(chromeWindow, to: frame)) != nil { return }
        var target = frame
        if let origin = AXValueCreate(.cgPoint, &target.origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, origin)
        }
        if let size = AXValueCreate(.cgSize, &target.size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, size)
        }
        if let origin = AXValueCreate(.cgPoint, &target.origin) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, origin)
        }
    }

    // Enforce the last frame the app accepted. Comparing against the accepted
    // size also allows for nonresizable windows and native minimum dimensions.
    func invalidateIfMoved(_ current: CGRect) {
        if parking == nil, let applied, !applied.near(current) { request = nil }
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
                parking = (owner, hidden)
                return
            }
        }
        if canMinimize && AXUIElementSetAttributeValue(element, key, kCFBooleanTrue) == .success {
            parking = (element, key)
        }
    }

    func unpark() {
        guard let parking else { return }
        AXUIElementSetAttributeValue(parking.target, parking.attribute, kCFBooleanFalse)
        self.parking = nil
        request = nil
    }

    func fit(to view: NSView) {
        guard let window = view.window, let primary = NSScreen.screens.first,
              view.bounds.width > 100, view.bounds.height > 60 else { return }
        let screen = window.convertToScreen(view.convert(view.bounds, to: nil))
        let target = WindowProjection.screenFrame(screen, primary: primary.frame)
        guard request != target, parking == nil else { return }
        request = target
        if let actual = Self.frame(of: element), actual.size == target.size {
            var point = target.origin
            if let position = AXValueCreate(.cgPoint, &point) {
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
            }
        } else {
            setFrame(target)
        }
        applied = Self.frame(of: element)
        if let rect = applied {
            // The pane may be at a screen edge or part of a nested split
            // whose aggregate minimum is larger than the workspace.
            let outer = WindowProjection.screenFrame(window.frame, primary: primary.frame).insetBy(dx: 6, dy: 6)
            var centered = CGPoint(
                x: max(outer.minX, min(outer.maxX - rect.width, (target.midX - rect.width / 2).rounded())),
                y: max(outer.minY, min(outer.maxY - rect.height, (target.midY - rect.height / 2).rounded())))
            guard rect.origin != centered else { return }
            if let position = AXValueCreate(.cgPoint, &centered) {
                AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position)
                applied = Self.frame(of: element)
            }
        }
    }

    func restore() {
        unpark()
        guard let applied, let current = Self.frame(of: element), current.near(applied) else { return }
        setFrame(original)
        request = nil
        self.applied = nil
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
