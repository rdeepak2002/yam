import AppKit
@preconcurrency import AVFoundation
@preconcurrency import ScreenCaptureKit

@MainActor
final class EmbeddedWindow: NSView {
    private var source: WindowSource?
    private var recoveries = [Date]()
    private let display = AVSampleBufferDisplayLayer()

    // Only the frame this panel already displays. Never capture the desktop
    // or restart a hidden window on behalf of a paired client.
    func mobileFrame() -> CIImage? {
        guard !stopped, window != nil, stream != nil, !display.isHidden,
              let buffer = display.sampleBufferRenderer.displayedPixelBuffer() else { return nil }
        return CIImage(cvPixelBuffer: buffer)
    }

    // Closing a neighboring split can temporarily remove and remount this
    // view. The old stream is invalid, but the same native window can still
    // fulfill the request. Never follow a replacement or a change of tab.
    func screenshotFrame() async -> CIImage? {
        let deadline = ContinuousClock.now + .seconds(5)
        let original = source
        let tab = workspace?.state?.tab.id
        let initialGeneration = generation
        func sameWindow() -> Bool {
            guard let original, let current = source else { return false }
            return original.id == current.id && original.started == current.started
                && original.bundle == current.bundle
        }
        while !stopped, !Task.isCancelled, ContinuousClock.now < deadline {
            let token = generation
            if token != initialGeneration || window == nil {
                guard original?.started != nil, sameWindow(), let state = workspace?.state,
                      state.tab.id == tab, state.tab.root.leaves.contains(where: { $0.id == pane.id }),
                      workspace?.views[pane.id] === self, !NSApp.isHidden else { break }
            }
            if window != nil {
                if let frame = await frameInStream(token, until: deadline), token == generation {
                    // Reconnection can itself resolve a replacement document.
                    guard original == nil || sameWindow() else { return nil }
                    return frame
                }
                guard token != generation else { break }
            }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { break }
        }
        return nil
    }

    private func frameInStream(_ token: UUID, until deadline: ContinuousClock.Instant) async -> CIImage? {
        let start = ContinuousClock.now
        var triedSnapshot = false
        while !stopped, window?.isMiniaturized == false, !isHiddenOrHasHiddenAncestor,
              !NSApp.isHidden, token == generation, !Task.isCancelled {
            if let frame = mobileFrame() { return frame }
            guard retry.isHidden, ContinuousClock.now < deadline else { break }
            // If the renderer is transitioning between buffers, request one
            // still of this stream's exact target. Discard it on suspension.
            if !triedSnapshot, ContinuousClock.now >= start + .milliseconds(400),
               let source, let target = lastTarget, let active = stream,
               target.windowID == source.window, target.owningApplication?.processID == source.pid,
               source.owner != nil, source.frame != nil {
                triedSnapshot = true
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let sample = try? await SCScreenshotManager.captureSampleBuffer(
                    contentFilter: filter, configuration: configuration(capturePixels))
                guard token == generation, active === stream, window?.isMiniaturized == false,
                      !NSApp.isHidden, !isHiddenOrHasHiddenAncestor, !stopped, !Task.isCancelled,
                      source.owner != nil, source.frame != nil else { return nil }
                if let frame = mobileFrame() { return frame }
                if let buffer = sample?.imageBuffer { return CIImage(cvPixelBuffer: buffer) }
            }
            do { try await Task.sleep(for: .milliseconds(40)) } catch { break }
        }
        return nil
    }

    private let message = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "Reconnect", target: nil, action: nil)
    private let choose = NSButton(title: "Choose Window or Tab…", target: nil, action: nil)
    private var stream: SCStream?
    private var capture: WindowCapture?
    private let videoQueue = DispatchQueue(label: "dev.yam.capture")
    private var lastTarget: SCWindow?
    private var capturePixels = CGSize.zero
    private var sink: WindowFrameSink?
    private var operation: Task<Void, Never>?
    private var nativeLaunch: Task<Void, Error>?
    private var check: Task<Void, Never>?
    private var firstFrameTimeout: Task<Void, Never>?
    private var fallback: Task<Void, Never>?
    private var idleDelay: Task<Void, Error>?
    private var generation = UUID()
    private let chrome: ChromePane
    private var sourceRect: CGRect = .zero {
        didSet { if oldValue.size != sourceRect.size { updateDisplayFrame() } }
    }
    private var placement: WindowPlacement?
    private let input = WindowInput()
    private var gesture = WindowGesture()
    private var chromeDragStart: Int?
    private var chromeRelease: (event: CGEvent, task: Task<Void, Never>)?
    private var awaitingChromeFocus = false
    private var initialKeys = [NSEvent]()
    private var interactiveUntil = ContinuousClock.now
    private var sheet: WindowTarget?
    private var sheetBlocked = false
    private var checkingMenu = false
    private var pressedItem: AXUIElement?
    private var nextSheetCheck = ContinuousClock.now
    private var routing = false
    private var orderCheck: Task<Void, Never>?
    private var queued = [CGEvent]()
    private var fitTask: Task<Void, Never>?
    private var tracking: NSTrackingArea?
    private var stopped = false
    private let pane: Node
    private let route: PreviewRoute?
    private var routeStarted = false
    private var needsNavigation = false
    private var lastCaption: String?
    private var pageAddress: String
    private weak var workspace: Workspace?

    init(_ pane: Node, workspace: Workspace) {
        self.pane = pane
        pageAddress = pane.source
        self.workspace = workspace
        route = pane.type == "browser" ? PreviewRoute(pane) : nil
        chrome = ChromePane(pane, workspace: workspace, route: route)
        source = workspace.settings.browsers?[pane.id]?.source ?? pane.appSource
        super.init(frame: .zero)
        wantsLayer = true
        updateTheme()
        layer?.masksToBounds = true
        display.videoGravity = .resizeAspect
        layer?.addSublayer(display)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.maximumNumberOfLines = 5
        message.translatesAutoresizingMaskIntoConstraints = false
        choose.target = self
        choose.action = #selector(chooseSource)
        retry.target = self
        retry.action = #selector(connect)
        addSubview(message)
        let buttons = NSStackView(views: [retry, choose])
        buttons.orientation = .vertical
        buttons.translatesAutoresizingMaskIntoConstraints = false
        addSubview(buttons)
        NSLayoutConstraint.activate([
            message.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.86),
            message.centerXAnchor.constraint(equalTo: centerXAnchor),
            message.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -16),
            buttons.centerXAnchor.constraint(equalTo: centerXAnchor),
            buttons.topAnchor.constraint(equalTo: message.bottomAnchor, constant: 12)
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

    private var projection: WindowProjection {
        WindowProjection(source: sourceRect, bounds: bounds)
    }

    private func updateDisplayFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = projection.viewport
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        alignCapture(to: sourceRect)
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
        if !fitOnce() { scheduleFit() }
    }

    private func fitOnce() -> Bool {
        guard window != nil, !stopped, let placement, let workspace, workspace.originalView !== self,
              !gesture.dragging || NSEvent.pressedMouseButtons == 0 else { return true }
        if workspace.settings.fitApps {
            guard placement.fit(to: self) else { return false }
            if stream != nil, let applied = placement.applied { alignCapture(to: applied) }
        } else {
            placement.restore()
        }
        let minimum = workspace.settings.fitApps ? placement.minimum : .zero
        if (workspace.minimums[pane.id] ?? .zero) != minimum {
            workspace.minimums[pane.id] = minimum == .zero ? nil : minimum
        }
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        workspace?.updateOrder()
        guard !stopped else { return }
        if window != nil {
            placement?.unpark()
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
            checkpoint()
            suspend()
        }
    }

    // A navigation may have completed between the last sample and a tab
    // switch or quit. Read it while the original window is still available.
    private func checkpoint() {
        guard stream != nil, let source, source.frame != nil else { return }
        updateDocument()
        try? checkTab()
    }

    func followWorkspace(_ parent: NSWindow) {
        if window != nil { fit() }
        else if workspace?.settings.fitApps == true { placement?.tuckBehind(parent) }
    }

    func canPresentInPlace(_ source: WindowSource) -> Bool {
        guard source.bundle == "org.blenderfoundation.blender",
              let workspace, workspace.settings.fitApps, workspace.settings.forwardsKeys(pane.id),
              workspace.settings.needsFocus(source), let window, window.attachedSheet == nil,
              window.isVisible, window.isOnActiveSpace, !window.styleMask.contains(.fullScreen),
              !isHiddenOrHasHiddenAncestor, visibleRect == bounds, sheet == nil, !sheetBlocked,
              let primary = NSScreen.screens.first, let actual = source.frame else { return false }
        let target = WindowProjection.screenFrame(window.convertToScreen(convert(bounds, to: nil)), primary: primary.frame)
        return WindowProjection.fitsInPlace(actual, inside: target)
    }

    func hasFocus(_ pid: pid_t?) -> Bool {
        guard window != nil, !stopped, let pid, source?.pid == pid else { return false }
        return placement?.isMain == true
    }

    func setParked(_ parked: Bool) {
        guard !stopped else { return }
        if parked {
            suspend()
            if let source { placement?.park(source) }
        } else if let window {
            placement?.unpark()
            if NSApp.isActive { window.orderFrontRegardless() }
            connect()
        }
    }

    private func show(_ text: String, canRetry: Bool) {
        if canRetry { discardInitialKeys() }
        message.stringValue = text
        message.isHidden = text.isEmpty
        choose.isHidden = !canRetry || pane.type != "window"
        retry.isHidden = !canRetry || isDriveHelper
        display.isHidden = !text.isEmpty
    }

    private var isDriveHelper: Bool {
        source?.bundle == "com.google.drivefs" && placement == nil
    }

    @objc private func chooseSource() {
        workspace?.chooser = (isDriveHelper || source?.tabID != nil ? "attach-chrome:" : "attach-window:") + pane.id
    }

    private func install(_ source: WindowSource) {
        lastTarget = nil
        needsNavigation = false
        var current = source
        if route != nil { current.page = nil }
        // A user may have reopened the document before our retry. A receipt
        // for the former process must not follow the pane to a borrowed window.
        if let lease = workspace?.settings.leases?[pane.id], !lease.matches(current) {
            workspace?.settings.leases?[pane.id] = nil
        }
        placement?.restore()
        placement = nil
        persist(current)
    }

    // Launch Services can finish opening a window after capture was cancelled.
    // Share one launch across remounts. On close, release only the window for
    // which this launch produced a receipt, even if the panel is already gone.
    private func openNative(_ name: String, requested: String?, browser: BrowserEngine?,
                            workspace: Workspace) async throws {
        if let nativeLaunch { return try await nativeLaunch.value }
        workspace.pendingNativeLaunches += 1
        let task = Task<Void, Error> { [self] in
            defer {
                nativeLaunch = nil
                workspace.pendingNativeLaunches -= 1
            }
            let canLaunch = { !self.stopped && workspace.settings.allowed(self.pane) }
            guard canLaunch() else { throw CancellationError() }
            let occupied = Set(workspace.state?.panes.filter { $0.id != pane.id }
                .compactMap { workspace.source(for: $0)?.window } ?? [])
            let record: (SourceLease) -> Void = { lease in
                guard workspace.settings.allowsLease(lease) else { return }
                if self.stopped { lease.close() }
                else { workspace.record(lease, for: self.pane.id) }
            }

            var current: WindowSource
            if let browser, browser != .webKit {
                let address = route != nil ? pageAddress : source?.page ?? pane.launch?.url ?? ""
                let target = route?.target(address) ?? URL(string: address)
                guard address.isEmpty || target.flatMap({ ChromeGroup.safeAddress($0.absoluteString) }) != nil
                else { throw AttachError(reason: "Enter an HTTP or HTTPS address without credentials.") }
                current = try await BrowserWindow.open(browser, target: address.isEmpty ? nil : target,
                                                       occupied: occupied, canLaunch: canLaunch, record: record)
            } else {
                current = try await ApplicationSource.resolve(name, previous: source, launch: pane.launch,
                                                              occupied: occupied, canLaunch: canLaunch, record: record)
            }
            guard canLaunch() else { return }
            current.requested = requested
            install(current)
            if NSApp.isActive { window?.orderFrontRegardless() }
        }
        nativeLaunch = task
        try await task.value
    }

    private func captureTarget(_ source: WindowSource) async throws -> SCWindow {
        func matches(_ item: SCWindow) -> Bool {
            item.windowID == source.window && item.owningApplication?.processID == source.pid &&
                item.owningApplication?.bundleIdentifier == source.bundle && source.pid != getpid()
        }
        // Keep only the selected window description across tab switches.
        // Never retain a live stream, a list of other windows or a frame.
        if let lastTarget, matches(lastTarget), source.started != nil, source.owner != nil,
           placement?.stillAttached(to: source) == true, CGPreflightScreenCaptureAccess() {
            return lastTarget
        }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        guard let target = content.windows.first(where: matches) else {
            throw AttachError(reason: "The original window is unavailable. Choose another window from Attach to Workspace.")
        }
        return target
    }

    @objc private func connect() {
        guard !stopped, window?.isMiniaturized == false, !NSApp.isHidden,
              route?.available != false else { return }
        suspend()
        show("Connecting to \(source?.application ?? pane.display)…", canRetry: false)
        awaitingChromeFocus = source?.bundle == Permission.chromeID ||
            (route != nil && workspace?.settings.browserEngine(pane.id) == .chrome) ||
            (pane.source.hasPrefix("app:") && BrowserEngine.matching(String(pane.source.dropFirst(4))) == .chrome)
        if awaitingChromeFocus, workspace?.state?.pane.id == pane.id, let window,
           window.attachedSheet == nil, window.firstResponder === window {
            window.makeFirstResponder(self)
        }
        let token = generation
        operation = Task { [weak self] in
            guard let self else { return }
            var resolved = false
            do {
                if isDriveHelper, let source {
                    guard let live = try WindowPlacement(source, pane: pane.id) else {
                        throw AttachError(reason: "This Google Drive background window has no visible content. To work in Drive, choose an open Chrome tab or a Finder window.")
                    }
                    placement = live
                }
                let engine = workspace?.settings.browserEngine(pane.id) ?? .webKit
                if try needsSource() || (needsNavigation && engine != .chrome) {
                    let old = source
                    let requested = old?.requested ?? (pane.source.hasPrefix("app:") ? String(pane.source.dropFirst(4)) : nil)
                    let name = requested ?? old?.application ?? pane.display
                    show("Opening \(name)…", canRetry: false)
                    let nativeOnly = pane.launch?.targeted == true || pane.launch?.new == true
                    let installed = nativeOnly ? nil : (route == nil ? BrowserEngine.matching(name) : engine)
                    if installed == .chrome || old?.tabID != nil {
                        let address = route != nil ? pane.source : old?.page ?? pane.launch?.url ?? (old == nil ? "" : nil)
                        var current = try await chrome.open(address, in: self)
                        guard generation == token, !Task.isCancelled else { return }
                        current.requested = requested
                        install(current)
                    } else if let workspace {
                        try await openNative(name, requested: requested, browser: installed, workspace: workspace)
                        guard generation == token, !Task.isCancelled else { return }
                    }
                }
                guard let source else { throw AttachError(reason: "Choose an application window.") }
                resolved = true
                let target = try await captureTarget(source)
                guard generation == token, !Task.isCancelled else { return }
                lastTarget = target
                if placement == nil { placement = try WindowPlacement(source, pane: pane.id) }
                if source.tabID != nil {
                    var current = source
                    try chrome.connect(&current, reconnectTunnel: needsNavigation)
                    needsNavigation = false
                    if current.tabID != source.tabID { persist(current) }
                }
                if placement == nil && !target.isOnScreen && source.tabID == nil {
                    _ = try ApplicationSource.savedFile(source, launch: pane.launch)
                    throw AttachError(reason: "\(source.application) has no visible window to display. Open the window first or choose another source.")
                }
                workspace?.updateOrder()
                workspace?.keepSourceBehind(source)
                updateDocument()
                if lastCaption == nil && source.tabID == nil { updateCaption(source.display) }
                // Keep the connecting state until the first fit settles. If
                // layout keeps changing, let the normal monitor take over.
                let deadline = ContinuousClock.now + .milliseconds(550)
                while !fitOnce(), ContinuousClock.now < deadline {
                    try await Task.sleep(for: .milliseconds(30))
                    guard generation == token, window != nil else { return }
                }
                // The window server can report the old size for the first few
                // frames after a fit. Use the bounds the app just accepted.
                sourceRect = placement?.applied ?? source.frame ?? target.frame
                let filter = SCContentFilter(desktopIndependentWindow: target)
                let density = window?.backingScaleFactor ?? CGFloat(filter.pointPixelScale)
                let config = configuration(WindowProjection.pixels(for: sourceRect.size, density: density))
                let sink = WindowFrameSink(renderer: display.sampleBufferRenderer, queue: videoQueue, ready: { [weak self] live in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        self.capture?.presented(live: live)
                        if live {
                            self.idleDelay?.cancel()
                            self.fallback?.cancel()
                            self.fallback = nil
                        }
                        guard self.firstFrameTimeout != nil else { return }
                        self.firstFrameTimeout?.cancel()
                        self.firstFrameTimeout = nil
                        self.show("", canRetry: false)
                        self.prepareChromeInput()
                        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            let fade = CABasicAnimation(keyPath: "opacity")
                            fade.fromValue = 0
                            fade.toValue = 1
                            fade.duration = 0.14
                            self.display.add(fade, forKey: "firstFrame")
                        }
                    }
                }) { [weak self] reason in
                    DispatchQueue.main.async {
                        guard let self, self.generation == token else { return }
                        self.recover(reason)
                    }
                }
                let active = SCStream(filter: filter, configuration: config, delegate: sink)
                try sink.attach(to: active)
                self.sink = sink
                self.stream = active
                // A protected or paused source may never emit a first frame
                // or report an error. Leave a way to pick another window.
                firstFrameTimeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(8)) } catch { return }
                    guard let self, generation == token else { return }
                    lastTarget = nil
                    suspend()
                    show("No live picture from \(source.application). Check that the window is visible and allows screen capture.", canRetry: true)
                }
                let capture = WindowCapture(active)
                self.capture = capture
                try await capture.waitForStart()
                guard generation == token, !Task.isCancelled else { return }
                if firstFrameTimeout != nil { watchStartup(source, filter: filter, token: token) }
                monitor(source)
            } catch {
                guard generation == token else { return }
                // Immediately after quit a closing window can still appear in
                // the shareable list but disappear before the first frame.
                // A failure to resolve a saved document needs its own message.
                // A stale window ID is expected in that case.
                let vanished = resolved && source?.frame == nil
                if stream != nil || vanished {
                    recover(vanished ? "The previous window closed." : "Waiting for the first live frame.")
                } else {
                    suspend()
                    if pane.launch != nil && source == nil { updateCaption(error.localizedDescription) }
                    show(error.localizedDescription, canRetry: true)
                }
            }
        }
    }

    private func persist(_ source: WindowSource) {
        self.source = source
        if route != nil { workspace?.settings.browsers?[pane.id]?.source = source }
        else { workspace?.send(["--from", pane.id, "navigate", source.encoded]) }
    }

    private func needsSource() throws -> Bool {
        guard let source, source.frame != nil, source.owner != nil else { return true }
        if source.tabID != nil { return try !chrome.isLive(source) }
        if let lease = workspace?.settings.leases?[pane.id], lease.owner == nil { return true }
        return false
    }

    private func updateCaption(_ title: String) {
        guard !title.isEmpty, title != lastCaption else { return }
        lastCaption = title
        workspace?.send(["--from", pane.id, "caption", "--", String(title.prefix(160))])
    }

    private func updateDocument() {
        guard var source, source.tabID == nil, let placement else { return }
        if let title = placement.title, !title.isEmpty {
            updateCaption(title)
            if title != source.title {
                source.title = title
                persist(source)
            }
        }
        if BrowserEngine.matching(source.bundle) != nil {
            guard let page = placement.page else { return }
            if let route {
                if let logical = route.logical(page), logical != pageAddress {
                    pageAddress = logical
                    workspace?.send(["--from", pane.id, "navigate", logical])
                }
            } else if source.page != page {
                source.page = page
                persist(source)
            }
            return
        }
        guard let doc = placement.document, doc != source.document else { return }
        source.document = doc
        if let title = placement.title, !title.isEmpty { source.title = title }
        persist(source)
    }

    private func checkTab() throws {
        guard var item = source, item.tabID != nil else { return }
        if try chrome.sample(&item), window?.firstResponder === self, window?.isKeyWindow == true,
           workspace?.state?.pane.id == pane.id, .now >= interactiveUntil {
            placement?.selectChromeAddress()
        }
        if source?.tabID != item.tabID || source?.page != item.page { persist(item) }
    }

    private func recover(_ error: String) {
        lastTarget = nil
        suspend()
        guard !stopped, window != nil else { return }
        recoveries = recoveries.filter { Date().timeIntervalSince($0) < 60 }
        guard recoveries.count < 3 else { show(error, canRetry: true); return }
        recoveries.append(Date())
        let seconds = recoveries.count
        show("\(error)\nRetrying \(source?.application ?? pane.display) in \(seconds)s…", canRetry: false)
        operation = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            self?.connect()
        }
    }

    // SCStream can report success but deliver no samples. Only in that
    // case, refresh the same window at reduced speed until streaming starts.
    private func watchStartup(_ source: WindowSource, filter: SCContentFilter, token: UUID) {
        fallback = Task { [weak self] in
            // Allow a normal stream to win without a second capture. A
            // stalled stream otherwise adds this wait on every tab return.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            let snapshots = source.bundle == Permission.chromeID ? WindowSnapshot() : nil
            var failures = 0
            while !Task.isCancelled {
                let start = ContinuousClock.now
                guard let self, generation == token, let sink, let window,
                      !window.isMiniaturized, !NSApp.isHidden,
                      source.owner != nil, source.frame != nil else { return }
                let size = capturePixels
                do {
                    let frame: WindowSnapshot.Frame
                    if let snapshot = await snapshots?.capture(window: source.window, pixels: size) {
                        frame = snapshot
                    } else {
                        guard !Task.isCancelled, generation == token, source.frame != nil,
                              source.owner != nil else { return }
                        guard size == capturePixels else { continue }
                        let sample = try await SCScreenshotManager.captureSampleBuffer(
                            contentFilter: filter, configuration: configuration(size))
                        frame = WindowSnapshot.Frame(sample: sample)
                    }
                    guard !Task.isCancelled, generation == token, !window.isMiniaturized,
                          !NSApp.isHidden, !isHiddenOrHasHiddenAncestor else { return }
                    if size == capturePixels, source.owner != nil, source.frame != nil {
                        sink.enqueueSnapshot(frame)
                    }
                    failures = 0
                } catch {
                    guard !Task.isCancelled, generation == token else { return }
                    failures += 1
                    if failures >= 3 {
                        recover("Window preview interrupted.")
                        return
                    }
                }
                do {
                    if failures != 0 || !window.occlusionState.contains(.visible) {
                        try await Task.sleep(for: .milliseconds(650))
                    } else if .now < interactiveUntil && workspace?.directView !== self {
                        // Pace from request start. Never queue captures or add
                        // another full frame delay to a slow window read.
                        try await Task.sleep(until: start + .milliseconds(17), clock: .continuous)
                    } else {
                        let delay = Task { try await Task.sleep(for: .milliseconds(100)) }
                        idleDelay = delay
                        try? await delay.value
                        guard generation == token else { return }
                        idleDelay = nil
                    }
                } catch { return }
            }
        }
    }

    private func monitor(_ source: WindowSource) {
        check = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(650))
                guard !Task.isCancelled, let self else { return }
                if placement == nil {
                    do { placement = try WindowPlacement(source, pane: pane.id) }
                    catch {
                        suspend()
                        show(error.localizedDescription, canRetry: true)
                        return
                    }
                }
                guard let current = source.frame, source.owner != nil else {
                    recover("The original window closed.")
                    return
                }
                _ = updateSheet(for: source)
                if workspace?.directView === self, !canPresentInPlace(source) { workspace?.cover(source.pid) }
                // Synchronous Chrome scripting and AX tree walks can stall the
                // main event loop. Defer metadata only, never liveness or fit.
                if source.bundle != Permission.chromeID || .now >= interactiveUntil {
                    updateDocument()
                    do { try checkTab() } catch {
                        recover(error.localizedDescription)
                        return
                    }
                }
                if workspace?.settings.fitApps == true {
                    placement?.invalidateIfMoved(current)
                    fit()
                }
                if placement?.applied == nil || workspace?.originalView === self { alignCapture(to: current) }
                workspace?.updateOrder()
            }
        }
    }

    func updateTheme() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = NSColor(Ink.base).cgColor
        display.isOpaque = false
        display.backgroundColor = NSColor(Ink.base).cgColor
        CATransaction.commit()
    }

    private func configuration(_ pixels: CGSize) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        capturePixels = pixels
        config.width = Int(pixels.width)
        config.height = Int(pixels.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 3
        // ScreenCaptureKit defaults to clear. Its backgroundColor is an
        // unretained CGColorRef, so a temporary color can dangle by the
        // time SCStream copies the configuration. Let the pane supply it.
        config.shouldBeOpaque = false
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        return config
    }

    private func alignCapture(to frame: CGRect) {
        sourceRect = frame
        guard let stream, let window else { return }
        let pixels = WindowProjection.pixels(for: frame.size, density: window.backingScaleFactor)
        guard pixels != capturePixels else { return }
        let config = configuration(pixels)
        let token = generation
        stream.updateConfiguration(config) { [weak self] error in
            if error != nil {
                DispatchQueue.main.async { if self?.generation == token { self?.connect() } }
            }
        }
    }

    private func suspend() {
        discardInitialKeys()
        interactiveUntil = .now
        if workspace?.directView === self { workspace?.cover() }
        orderCheck?.cancel()
        gesture = WindowGesture()
        chromeRelease?.task.cancel()
        chromeRelease = nil
        chromeDragStart = nil
        sheet = nil
        sheetBlocked = false
        checkingMenu = false
        pressedItem = nil
        input.cancel(source)
        queued.removeAll()
        routing = false
        generation = UUID()
        fitTask?.cancel()
        operation?.cancel()
        check?.cancel()
        idleDelay?.cancel()
        idleDelay = nil
        fallback?.cancel()
        fallback = nil
        firstFrameTimeout?.cancel()
        firstFrameTimeout = nil
        capture?.stop()
        capture = nil
        sink?.retire()
        stream = nil
        sink = nil
    }

    var canDetach: Bool { !stopped && nativeLaunch == nil && source?.owner != nil }

    func stop(preserving: Bool, detach: Bool = false) {
        guard !stopped else { return }
        if preserving { checkpoint() }
        stopped = true
        route?.stop()
        suspend()
        let lease = workspace?.settings.leases?[pane.id]
        placement?.restore(geometry: detach || lease?.createdWindow != true)
        if detach {
            if let source {
                if let placement { placement.focus(source) }
                else { source.owner?.activate() }
            }
            return
        }
        if let source { chrome.release(source) }
        lease?.close(placement: placement)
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

    private func updateSheet(for source: WindowSource) -> Bool {
        nextSheetCheck = .now + .milliseconds(150)
        do {
            let previous = sheet?.id
            sheet = try placement?.sheet(for: source.pid)
            if previous != sheet?.id { workspace?.keepSourceBehind(source, sheet: sheet?.id) }
            if sheetBlocked {
                sheetBlocked = false
                show("", canRetry: false)
            }
            return true
        } catch {
            sheetBlocked = true
            show(error.localizedDescription, canRetry: true)
            return false
        }
    }

    private func pointer(_ event: NSEvent) {
        guard let source, stream != nil, !display.isHidden, event.cgEvent != nil,
              sourceRect.width > 0, sourceRect.height > 0 else { return }
        var drop: (TerminalView, Int)?
        if source.bundle == Permission.chromeID {
            if event.type == .leftMouseDown {
                finishChromeRelease(source)
                chromeDragStart = NSPasteboard(name: .drag).changeCount
            } else if event.type == .leftMouseUp {
                defer { chromeDragStart = nil }
                // A mirrored Chrome window can start a native drag without
                // AppKit delivering a drop to the panel under the pointer.
                if gesture.dragging, let start = chromeDragStart, let window,
                   let terminal = workspace?.views.values.compactMap({ $0 as? TerminalView }).first(where: {
                       $0.window === window && !$0.isHiddenOrHasHiddenAncestor &&
                       $0.visibleRect.contains($0.convert(event.locationInWindow, from: nil))
                   }) {
                    drop = (terminal, start)
                }
            }
        }
        let local = convert(event.locationInWindow, from: nil)
        let button = event.type == .scrollWheel || event.type == .mouseMoved ? 0 : event.buttonNumber
        let down = [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
        if event.type != .mouseMoved {
            interactiveUntil = .now + .milliseconds(400)
            idleDelay?.cancel()
        }
        if down && !updateSheet(for: source) { return }
        guard let point = projection.point(local) else { return }
        let target = sheet ?? WindowTarget(id: source.window, frame: sourceRect)
        if event.type == .leftMouseUp, let pressedItem {
            self.pressedItem = nil
            if let item = placement?.contextItem(at: point, pid: source.pid), CFEqual(item, pressedItem) {
                AXUIElementPerformAction(item, kAXPressAction as CFString)
            } else {
                checkingMenu = true
            }
            return
        }
        if down {
            let check = checkingMenu && sheet == nil && event.type == .leftMouseDown
            checkingMenu = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
            pressedItem = check ? placement?.contextItem(at: point, pid: source.pid) : nil
            if pressedItem != nil { return }
        }
        guard let destination = gesture.destination(event.type, button: button, at: point, in: target) else { return }
        if down {
            discardInitialKeys()
            window?.makeFirstResponder(self)
            guard WindowInput.supported else {
                show("This macOS version requires native input. Use the pane gear to show the original window.", canRetry: true)
                return
            }
            if !CGPreflightPostEventAccess() {
                CGRequestPostEventAccess()
                show("Allow Accessibility access for YAM to control this window.", canRetry: true)
                return
            }
            if destination.id == source.window { beginInput(source) }
        }
        if event.type == .scrollWheel, workspace?.directView !== self, canPresentInPlace(source) {
            beginInput(source)
        }
        input.pointer(event, at: point, in: destination.frame, window: destination.id) { copy in
            guard let (terminal, start) = drop, copy.type == .leftMouseUp else {
                forward(copy, to: source)
                return
            }
            // Chromium starts its native drag asynchronously. If a fast
            // release outruns that drag, Chrome can consume the *next*
            // gesture instead. Hold only the original cross-panel release.
            let task = Task { [weak self, weak terminal] in
                let board = NSPasteboard(name: .drag)
                for _ in 0..<12 {
                    if board.changeCount != start { break }
                    do { try await Task.sleep(for: .milliseconds(8)) } catch { return }
                }
                guard !Task.isCancelled, let self else { return }
                finishChromeRelease(source)
                terminal?.acceptChromeDrag(since: start)
            }
            chromeRelease = (copy, task)
        }
        if down || [.leftMouseUp, .rightMouseUp, .otherMouseUp].contains(event.type) {
            // A background source can order itself forward on mouse-up.
            // Restore only the relative order, never activate either app.
            orderCheck?.cancel()
            orderCheck = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self else { return }
                workspace?.keepSourceBehind(source, sheet: sheet?.id)
            }
        }
    }

    private func finishChromeRelease(_ source: WindowSource) {
        guard let pending = chromeRelease else { return }
        chromeRelease = nil
        pending.task.cancel()
        forward(pending.event, to: source)
    }

    // Some toolkits reject the first click while inactive. Give those apps
    // keyboard focus *under* the workspace and keep YAM above their windows.
    // Only explicit input can begin a handoff. Never raise on hover or restore.
    private func beginInput(_ source: WindowSource, editing: Bool = false) {
        if !editing { workspace?.cover(source.pid) }
        guard let window, !window.styleMask.contains(.fullScreen), let placement, let workspace, !routing,
              let owner = source.owner, NSApp.isActive || owner.isActive else { return }
        if editing {
            // An inactive AppKit document may accept text but ignore editing
            // commands even when Accessibility reports a main window. Wait
            // for an actual shortcut. Leave browsers and explicit choices alone.
            guard sheet == nil,
                  workspace.settings.compatibility?[source.bundle] == nil,
                  BrowserEngine.matching(source.bundle) == nil,
                  !workspace.settings.needsFocus(source) else { return }
            workspace.cover(source.pid)
        } else {
            guard workspace.settings.needsFocus(source) else { return }
        }
        if !editing { workspace.interactInPlace(self, source: source) }
        if owner.isActive && placement.isMain {
            if workspace.directView === self { placement.focus(source) }
            return
        }
        routing = true
        let token = generation
        placement.focus(source)
        if workspace.directView !== self { window.orderFrontRegardless() }
        Task { [weak self, weak window] in
            // focus() often completes synchronously. Don't hold an already
            // focused app's mouse-down for another display refresh.
            let deadline = ContinuousClock.now + .milliseconds(150)
            while !owner.isActive || !placement.isMain {
                if ContinuousClock.now >= deadline { break }
                try? await Task.sleep(for: .milliseconds(5))
                guard self?.generation == token else { return }
            }
            guard let self, self.generation == token else { return }
            if workspace.directView === self && (!owner.isActive || !placement.isMain || !canPresentInPlace(source)) {
                workspace.cover()
            }
            if owner.isActive && workspace.directView !== self { window?.orderFrontRegardless() }
            routing = false
            defer { queued.removeAll() }
            guard !stopped, self.window != nil else { return }
            for event in queued { input.deliver(event, to: source, frame: sourceRect) }
            if !workspace.settings.forwardsKeys(pane.id), owner.isActive {
                NSApp.activate()
                window?.makeKeyAndOrderFront(nil)
            }
        }
    }

    private func forward(_ event: CGEvent, to source: WindowSource) {
        if routing { queued.append(event) }
        else { input.deliver(event, to: source, frame: sourceRect) }
    }

    func showOriginal() {
        guard let source else { return }
        workspace?.revealOriginal(self)
        if let placement { placement.focus(source) }
        else { source.owner?.activate() }
    }

    func resumeFit() {
        placement?.endOriginalInteraction()
        // Repositioning during mouse-down would make mouse-up land at
        // a different local point. Let layout run after this event.
        scheduleFit()
    }

    private func discardInitialKeys() {
        awaitingChromeFocus = false
        initialKeys.removeAll()
    }

    func cancelPendingTyping() { initialKeys.removeAll() }

    override func resignFirstResponder() -> Bool {
        cancelPendingTyping()
        return super.resignFirstResponder()
    }

    private func prepareChromeInput() {
        defer { cancelPendingTyping() }
        guard awaitingChromeFocus, let source, source.bundle == Permission.chromeID,
              source.owner != nil, let placement,
              let workspace, workspace.state?.pane.id == pane.id,
              let window, window.isKeyWindow, window.firstResponder === self,
              window.attachedSheet == nil, !isHiddenOrHasHiddenAncestor else { return }
        awaitingChromeFocus = false
        let requested = workspace.takeAddressFocus(pane.id)
        let blank = placement.isChromeNewTab
        guard requested || blank,
              placement.selectChromeAddress(selectAll: requested && !blank) else { return }
        // Only replay into the confirmed address bar of a blank tab. Never
        // let keys typed during capture startup reach a web page or dialog.
        // The connection's first-frame timeout and suspend() own the
        // queue lifetime. A cold stream can take several seconds to start.
        guard blank, !initialKeys.isEmpty, updateSheet(for: source), sheet == nil else { return }
        for event in initialKeys { keyboard(event) }
    }

    func intercept(_ event: NSEvent) -> Bool {
        if awaitingChromeFocus, event.type != .flagsChanged {
            if !display.isHidden { prepareChromeInput() }
            else if workspace?.state?.pane.id == pane.id, window?.isKeyWindow == true,
                    event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                    let text = event.characters, !text.isEmpty,
                    text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && !(0xF700...0xF8FF).contains($0.value) }) {
                if initialKeys.count < 256 { initialKeys.append(event) }
                return true
            } else if event.type == .keyDown {
                cancelPendingTyping()
            }
        }
        guard workspace?.settings.forwardsKeys(pane.id) == true, !display.isHidden, stream != nil else { return false }
        keyboard(event)
        return true
    }

    private func keyboard(_ event: NSEvent) {
        guard let source, stream != nil, !display.isHidden else { return }
        if source.bundle == Permission.chromeID, event.type == .keyDown {
            interactiveUntil = .now + .milliseconds(300)
            idleDelay?.cancel()
        }
        if event.type == .keyDown && !event.isARepeat,
           .now >= nextSheetCheck || event.keyCode == 36 || event.keyCode == 53,
           !updateSheet(for: source) { return }
        if event.type == .keyDown && !event.isARepeat && event.modifierFlags.contains(.command) {
            let modifiers = event.modifierFlags.intersection([.option, .control, .shift])
            let letter = event.charactersIgnoringModifiers?.lowercased()
            if (modifiers.isEmpty && ["a", "c", "v", "x", "z"].contains(letter)) ||
                (modifiers == .shift && letter == "z") {
                beginInput(source, editing: true)
            }
        }
        if let key = input.key(event, to: sheet?.id ?? source.window) { forward(key, to: source) }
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
