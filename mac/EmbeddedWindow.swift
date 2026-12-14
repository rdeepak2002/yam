import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

private final class FrameSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let renderer: AVSampleBufferVideoRenderer
    private let onStop: @Sendable (String) -> Void
    init(renderer: AVSampleBufferVideoRenderer, onStop: @escaping @Sendable (String) -> Void) {
        self.renderer = renderer
        self.onStop = onStop
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, sampleBuffer.imageBuffer != nil else { return }
        if renderer.status == .failed { renderer.flush() }
        if renderer.isReadyForMoreMediaData {
            renderer.enqueue(sampleBuffer)
        }
    }
    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop(error.localizedDescription)
    }
}

@MainActor
final class EmbeddedWindow: NSView {
    // CoreGraphics exports this setter on macOS but does not include it in
    // the public Swift overlay. Probe availability instead of a hard link.
    private typealias SetLocalPoint = @convention(c) (CGEvent, CGPoint) -> Void
    private static let setLocalPoint: SetLocalPoint? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetLocalPoint.self)
    }()
    private var source: WindowSource?
    private var recoveries = [Date]()
    private let display = AVSampleBufferDisplayLayer()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Reconnect", target: nil, action: nil)
    private var stream: SCStream?
    private var sink: FrameSink?
    private var operation: Task<Void, Never>?
    private var check: Task<Void, Never>?
    private var generation = UUID()
    private var originalTab: Int?
    private var sourceRect: CGRect = .zero {
        didSet { if oldValue.size != sourceRect.size { updateDisplayFrame() } }
    }
    private var inputDeadline = ContinuousClock.now
    private var cover: Task<Void, Never>?
    private var placement: WindowPlacement?
    private var routing = false
    private var queued = [CGEvent]()
    private var fitTask: Task<Void, Never>?
    private var tracking: NSTrackingArea?
    private var lastPoint: CGPoint?
    private var stopped = false
    private let pane: Node
    private let route: PreviewRoute?
    private var routeStarted = false
    private var needsNavigation = false
    private var address: String
    private var pageTitle = ""
    private weak var workspace: Workspace?

    init(_ pane: Node, workspace: Workspace) {
        self.pane = pane
        self.workspace = workspace
        route = pane.type == "browser" ? PreviewRoute(pane) : nil
        address = pane.source
        source = workspace.settings.browsers?[pane.id]?.source ?? pane.appSource
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(Ink.base).cgColor
        layer?.masksToBounds = true
        display.videoGravity = .resizeAspect
        layer?.addSublayer(display)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.maximumNumberOfLines = 5
        message.translatesAutoresizingMaskIntoConstraints = false
        retry.translatesAutoresizingMaskIntoConstraints = false
        retry.target = self
        retry.action = #selector(connect)
        addSubview(message)
        addSubview(retry)
        NSLayoutConstraint.activate([
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.86),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -16),
            retry.centerXAnchor.constraint(equalTo: centerXAnchor),
            retry.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12)
        ])
        show("Connecting to \(pane.display)…", canRetry: false)
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func layout() {
        super.layout()
        updateDisplayFrame()
        scheduleFit()
    }

    private var imageScale: CGFloat {
        min(1, bounds.width / max(sourceRect.width, 1), bounds.height / max(sourceRect.height, 1))
    }

    private func updateDisplayFrame() {
        let width = sourceRect.width * imageScale
        let height = sourceRect.height * imageScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        CATransaction.commit()
    }

    private func scheduleFit() {
        fitTask?.cancel()
        guard window != nil, placement != nil else { return }
        fitTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            self?.fit()
        }
    }

    func fit() {
        guard window != nil, !stopped, let placement, let workspace else { return }
        if workspace.settings.fitApps { placement.fit(to: self) }
        else { placement.restore() }
        let minimum = workspace.settings.fitApps ? placement.minimum : .zero
        if workspace.minimums[pane.id] != minimum {
            workspace.minimums[pane.id] = minimum
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !stopped else { return }
        if window != nil {
            placement?.park(false)
            if let route, !routeStarted {
                routeStarted = true
                route.start { [weak self] info in
                    guard let self, !stopped else { return }
                    if let info {
                        suspend()
                        show(info, canRetry: false)
                    } else {
                        needsNavigation = pane.via != nil
                        if window != nil { connect() }
                    }
                }
            } else { connect() }
            if workspace?.state?.pane.id == pane.id { workspace?.focusView(pane.id) }
        } else {
            suspend()
        }
    }

    func followWorkspace(_ parent: NSWindow) {
        if window != nil { fit() }
        else if workspace?.settings.fitApps == true { placement?.tuckBehind(parent) }
    }

    func setParked(_ parked: Bool) {
        guard !stopped else { return }
        if parked {
            suspend()
            placement?.park(true)
        } else if let window {
            placement?.park(false)
            if NSApp.isActive { window.orderFrontRegardless() }
            connect()
        }
    }

    private func show(_ text: String, canRetry: Bool) {
        message.stringValue = text
        message.isHidden = text.isEmpty
        retry.isHidden = !canRetry
        display.isHidden = !text.isEmpty
    }

    @objc private func connect() {
        guard !stopped, route?.available != false else { return }
        suspend()
        show("Connecting to \(source?.application ?? pane.display)…", canRetry: false)
        let token = generation
        operation = Task { [weak self] in
            guard let self else { return }
            do {
                if try needsSource() {
                    let old = source
                    let requested = old?.requested ?? (pane.source.hasPrefix("app:") ? String(pane.source.dropFirst(4)) : nil)
                    let name = requested ?? old?.application ?? pane.display
                    show("Opening \(name)…", canRetry: false)
                    let currentSource: WindowSource
                    if let route {
                        let target = route.target(address)?.absoluteString
                        guard address.isEmpty || target != nil else { throw AttachError(reason: "Invalid preview address.") }
                        currentSource = try await Chrome.open(target ?? "", parent: window)
                        needsNavigation = false
                    } else if old?.tabID != nil && old?.page == nil {
                        throw AttachError(reason: "Reattach the Chrome tab to restore this page.")
                    } else {
                        currentSource = try await ApplicationSource.resolve(name, previous: old, launch: pane.launch, parent: window)
                    }
                    guard generation == token, !Task.isCancelled else { return }
                    var current = currentSource
                    current.requested = requested
                    if route != nil { current.page = nil }
                    placement?.restore()
                    placement = nil
                    originalTab = nil
                    persist(current)
                }
                guard let source else { throw AttachError(reason: "Choose an application window.") }
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
                guard generation == token, !Task.isCancelled else { return }
                guard let target = content.windows.first(where: {
                    $0.windowID == source.window && $0.owningApplication?.processID == source.pid &&
                    $0.owningApplication?.bundleIdentifier == source.bundle && source.pid != getpid()
                }) else {
                    throw AttachError(reason: "The original window is unavailable. Choose another window from Attach to Workspace.")
                }
                if let tabID = source.tabID, let window = source.browserWindow {
                    let previous = try Chrome.select(tabID, in: window)
                    if originalTab == nil { originalTab = previous }
                    pageTitle = ""
                    if needsNavigation, let target = route?.target(address) {
                        try Chrome.navigate(target.absoluteString, tab: tabID, in: window)
                        needsNavigation = false
                    }
                }
                if placement == nil { placement = WindowPlacement(source) }
                updateDocument()
                workspace?.send(["--from", pane.id, "caption", source.display])
                fit()
                sourceRect = windowFrame(source.window) ?? target.frame
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let config = configuration(sourceRect, density: CGFloat(filter.pointPixelScale))
                let sink = FrameSink(renderer: display.sampleBufferRenderer) { [weak self] reason in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        self.recover(reason)
                    }
                }
                let active = SCStream(filter: filter, configuration: config, delegate: sink)
                try active.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "dev.yam.capture.\(pane.id)"))
                self.sink = sink
                self.stream = active
                try await active.startCapture()
                guard generation == token, !Task.isCancelled else {
                    try? await active.stopCapture()
                    return
                }
                show("", canRetry: false)
                monitor(source)
            } catch {
                guard generation == token else { return }
                suspend()
                show(error.localizedDescription, canRetry: true)
            }
        }
    }

    private func persist(_ source: WindowSource) {
        self.source = source
        if route != nil { workspace?.settings.browsers?[pane.id]?.source = source }
        else { workspace?.send(["--from", pane.id, "navigate", source.encoded]) }
    }

    private func needsSource() throws -> Bool {
        guard let source, windowFrame(source.window) != nil,
              NSRunningApplication(processIdentifier: source.pid)?.bundleIdentifier == source.bundle else { return true }
        if let tab = source.tabID, let browser = source.browserWindow,
           case .closed = try Chrome.state(of: tab, in: browser) { return true }
        return false
    }

    private func updateDocument() {
        guard var source, source.tabID == nil, let doc = placement?.document, doc != source.document else { return }
        source.document = doc
        persist(source)
    }

    private func checkTab(_ tab: Int, in browser: Int) -> Bool {
        do {
            switch try Chrome.state(of: tab, in: browser) {
            case .closed:
                recover("The attached tab closed.")
                return false
            case .switched(let id):
                if route != nil, id > 0, var item = source {
                    // A dedicated browser window follows its active tab. The
                    // tab chooser pins a specific object in a borrowed window.
                    item.tabID = id
                    originalTab = id
                    persist(item)
                    return true
                }
                suspend()
                show("Chrome switched tabs. Reconnect to show the selected tab.", canRetry: true)
                return false
            case .selected(let url, let title):
                if !title.isEmpty && title != pageTitle {
                    pageTitle = title
                    workspace?.send(["--from", pane.id, "caption", String(title.prefix(160))])
                }
                if let route {
                    if let logical = route.logical(url), logical != address {
                        address = logical
                        workspace?.send(["--from", pane.id, "navigate", logical])
                    }
                } else if var item = source, item.page != url,
                          let page = URL(string: url), ["https","http"].contains(page.scheme?.lowercased()),
                          page.user == nil, page.password == nil {
                    item.page = url
                    persist(item)
                }
                return true
            }
        } catch {
            recover(error.localizedDescription)
            return false
        }
    }

    private func recover(_ error: String) {
        suspend()
        guard !stopped, window != nil else { return }
        recoveries = recoveries.filter { Date().timeIntervalSince($0) < 60 }
        guard recoveries.count < 3 else { show(error, canRetry: true); return }
        recoveries.append(Date())
        show("Restoring \(source?.application ?? pane.display)…", canRetry: true)
        let seconds = recoveries.count
        operation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.connect()
        }
    }

    private func monitor(_ source: WindowSource) {
        check = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, let self else { return }
                fit()
                guard let current = windowFrame(source.window) else {
                    recover("The original window closed.")
                    return
                }
                updateDocument()
                if let tab = self.source?.tabID, let browser = source.browserWindow, !checkTab(tab, in: browser) { return }
                if workspace?.settings.fitApps == true {
                    placement?.invalidateIfMoved(current)
                    fit()
                }
                let aligned = windowFrame(source.window) ?? current
                if aligned.size != sourceRect.size { refreshSize(aligned) }
                sourceRect = aligned
                keepSourceBehind(source)
            }
        }
    }

    private func configuration(_ frame: CGRect, density: CGFloat) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        let scale = min(density, 2560 / max(1, frame.width))
        config.width = max(2, Int(frame.width * scale))
        config.height = max(2, Int(frame.height * scale))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return config
    }

    private func refreshSize(_ frame: CGRect) {
        guard let stream, let window else { return }
        let config = configuration(frame, density: window.backingScaleFactor)
        let token = generation
        stream.updateConfiguration(config) { [weak self] error in
            if error != nil {
                DispatchQueue.main.async { if self?.generation == token { self?.connect() } }
            }
        }
    }

    private func suspend() {
        cover?.cancel()
        queued.removeAll()
        routing = false
        generation = UUID()
        fitTask?.cancel()
        operation?.cancel()
        check?.cancel()
        if let active = stream { active.stopCapture(completionHandler: { _ in }) }
        stream = nil
        sink = nil
        display.sampleBufferRenderer.flush()
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        route?.stop()
        suspend()
        placement?.restore()
        if let tab = source?.tabID, let browser = source?.browserWindow, let previous = originalTab, previous != tab {
            _ = try? Chrome.select(previous, in: browser, onlyIf: tab)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let new = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved],
                                 owner: self, userInfo: nil)
        tracking = new
        addTrackingArea(new)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func pointer(_ event: NSEvent) {
        guard let source, stream != nil, !display.isHidden, let original = event.cgEvent,
              sourceRect.width > 0, sourceRect.height > 0 else { return }
        let local = convert(event.locationInWindow, from: nil)
        let scale = imageScale
        guard scale > 0 else { return }
        let point = CGPoint(x: sourceRect.midX + (local.x - bounds.midX) / scale,
                            y: sourceRect.midY - (local.y - bounds.midY) / scale)
        let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        if down {
            guard sourceRect.contains(point) else { return }
            guard point.x > sourceRect.minX + 4, point.x < sourceRect.maxX - 4,
                  point.y > sourceRect.minY + 4, point.y < sourceRect.maxY - 4 else { return }
            window?.makeFirstResponder(self)
            guard Self.setLocalPoint != nil else {
                show("This macOS version requires native input. Use the keyboard menu to show the original window.", canRetry: true)
                return
            }
            if !CGPreflightPostEventAccess() {
                CGRequestPostEventAccess()
                show("Allow Accessibility access for YAM to control this window.", canRetry: true)
                return
            }
            beginInput(source)
        }
        if event.type == .mouseMoved && !sourceRect.contains(point) { return }
        // Blender and other viewport applications use the last motion event
        // to resolve a button press, including a click before any hover event.
        func post(_ copy: CGEvent) {
            copy.location = point
            copy.flags = original.flags
            Self.setLocalPoint?(copy, CGPoint(x: point.x - sourceRect.minX, y: point.y - sourceRect.minY))
            copy.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(source.window))
            copy.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(source.window))
            forward(copy, to: source)
        }
        let relative = CGPoint(x: point.x - sourceRect.minX, y: sourceRect.maxY - point.y)
        if down || event.type == .scrollWheel,
           let move = NSEvent.mouseEvent(with: .mouseMoved, location: relative, modifierFlags: event.modifierFlags,
                                         timestamp: event.timestamp, windowNumber: Int(source.window), context: nil,
                                         eventNumber: 0, clickCount: 0, pressure: 0)?.cgEvent?.copy() {
            post(move)
        }
        guard Self.setLocalPoint != nil else { return }
        let wheel = event.type == .scrollWheel
        guard let copy = NSEvent.mouseEvent(with: wheel ? .mouseMoved : event.type, location: relative, modifierFlags: event.modifierFlags,
                               timestamp: event.timestamp, windowNumber: Int(source.window), context: nil,
                               eventNumber: wheel ? 0 : event.eventNumber, clickCount: wheel ? 0 : event.clickCount,
                               pressure: wheel ? 0 : event.pressure)?.cgEvent?.copy()
        else { return }
        if wheel {
            copy.type = .scrollWheel
            let fields: [CGEventField] = [.scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
                .scrollWheelEventDeltaAxis3, .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
                .scrollWheelEventPointDeltaAxis3, .scrollWheelEventIsContinuous, .scrollWheelEventScrollPhase,
                .scrollWheelEventMomentumPhase, .scrollWheelEventScrollCount]
            for field in fields { copy.setIntegerValueField(field, value: original.getIntegerValueField(field)) }
            for field in [CGEventField.scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2, .scrollWheelEventFixedPtDeltaAxis3] {
                copy.setDoubleValueField(field, value: original.getDoubleValueField(field))
            }
        } else {
            copy.setIntegerValueField(.mouseEventButtonNumber, value: Int64(event.buttonNumber))
            copy.setIntegerValueField(.mouseEventClickState, value: original.getIntegerValueField(.mouseEventClickState))
            copy.setDoubleValueField(.mouseEventPressure, value: original.getDoubleValueField(.mouseEventPressure))
        }
        if let lastPoint, event.type != .scrollWheel {
            copy.setDoubleValueField(.mouseEventDeltaX, value: point.x - lastPoint.x)
            copy.setDoubleValueField(.mouseEventDeltaY, value: point.y - lastPoint.y)
        }
        lastPoint = point
        post(copy)
    }

    // Some toolkits reject the first click while inactive. Give those apps
    // keyboard focus *under* the workspace and keep YAM above their windows.
    // Only a click can begin a handoff. Never raise on hover, launch or restore.
    private func beginInput(_ source: WindowSource) {
        keepPanelInFront(source)
        guard let window, !window.styleMask.contains(.fullScreen), let placement, let workspace, !routing,
              workspace.settings.needsFocus(source),
              let owner = NSRunningApplication(processIdentifier: source.pid), !owner.isActive else { return }
        routing = true
        let token = generation
        placement.focus(source)
        window.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self, weak window] in
            if owner.isActive { window?.orderFrontRegardless() }
            guard let self, self.generation == token else { return }
            routing = false
            defer { queued.removeAll() }
            guard !stopped, self.window != nil else { return }
            for event in queued { event.postToPid(source.pid) }
        }
    }

    // An inactive app can order its own window to the front after mouse-up.
    // Cover only this gesture and give up immediately if another app is chosen.
    private func keepSourceBehind(_ source: WindowSource) {
        guard let window, NSApp.isActive, window.isKeyWindow, !window.isMiniaturized,
              let primary = NSScreen.screens.first else { return }
        let center = CGPoint(x: sourceRect.midX, y: primary.frame.height - sourceRect.midY)
        if window.frame.contains(center), NSWindow.windowNumber(at: center, belowWindowWithWindowNumber: 0) == Int(source.window) {
            window.orderFrontRegardless()
        }
    }

    private func keepPanelInFront(_ source: WindowSource) {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        inputDeadline = .now + .milliseconds(450)
        if cover != nil && cover?.isCancelled == false { return }
        let level = window.level
        window.level = .floating
        cover = Task { [weak self, weak window] in
            defer {
                self?.cover = nil
                window?.level = level
                if let window, window.isVisible, !window.isMiniaturized, !NSApp.isHidden,
                   NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == source.pid {
                    window.orderFrontRegardless()
                }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(45)) } catch { return }
                guard let self, let window, window.isVisible, !window.isMiniaturized,
                      let active = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      active == getpid() || active == source.pid else { return }
                if active == source.pid && workspace?.settings.needsFocus(source) == false {
                    NSApp.activate()
                    window.makeKeyAndOrderFront(nil)
                }
                if ContinuousClock.now > inputDeadline && NSEvent.pressedMouseButtons == 0 { return }
            }
        }
    }

    private func forward(_ event: CGEvent, to source: WindowSource) {
        if routing { queued.append(event) }
        else { event.postToPid(source.pid) }
    }

    func showOriginal() {
        guard let source else { return }
        if let placement { placement.focus(source) }
        else { NSRunningApplication(processIdentifier: source.pid)?.activate() }
    }

    func intercept(_ event: NSEvent) -> Bool {
        guard workspace?.settings.forwardsKeys(pane.id) == true, !display.isHidden, stream != nil else { return false }
        keyboard(event)
        return true
    }

    private func keyboard(_ event: NSEvent) {
        guard let source, stream != nil, !display.isHidden else { return }
        guard let copy = event.cgEvent?.copy() else { return }
        if let lastPoint { copy.location = lastPoint }
        forward(copy, to: source)
    }
    override func mouseDown(with event: NSEvent) { pointer(event) }
    override func mouseUp(with event: NSEvent) { pointer(event) }
    override func mouseDragged(with event: NSEvent) { pointer(event) }
    override func mouseMoved(with event: NSEvent) { pointer(event) }
    override func otherMouseDown(with event: NSEvent) { pointer(event) }
    override func otherMouseUp(with event: NSEvent) { pointer(event) }
    override func otherMouseDragged(with event: NSEvent) { pointer(event) }
    override func rightMouseDown(with event: NSEvent) { pointer(event) }
    override func rightMouseUp(with event: NSEvent) { pointer(event) }
    override func rightMouseDragged(with event: NSEvent) { pointer(event) }
    override func scrollWheel(with event: NSEvent) { pointer(event) }
    override func keyDown(with event: NSEvent) { keyboard(event) }
    override func keyUp(with event: NSEvent) { keyboard(event) }
    override func flagsChanged(with event: NSEvent) { keyboard(event) }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.contains(.command),
              ["c", "v", "x", "a", "z", "f", "s", "r", "l"].contains(event.charactersIgnoringModifiers?.lowercased()) else { return false }
        keyboard(event)
        return true
    }
}
