import AppKit
import WebKit

@MainActor
final class BrowserView: NSView, WKNavigationDelegate, WKUIDelegate, NSTextFieldDelegate {
    let web = WKWebView(frame: .zero, configuration: BrowserUserAgent.configuration())
    private(set) var documentID = UUID()
    private let address = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let pane: Node
    private weak var workspace: Workspace?
    private let route: PreviewRoute
    private var titleObserver: NSKeyValueObservation?
    private var urlObserver: NSKeyValueObservation?
    private var persistedURL: String
    private weak var uploadPanel: NSOpenPanel?

    init(_ pane: Node, workspace: Workspace) {
        persistedURL = pane.source
        self.pane = pane
        route = PreviewRoute(pane)
        self.workspace = workspace
        super.init(frame: NSRect(x: 0, y: 0, width: 680, height: 480))
        let bar = NSStackView()
        bar.spacing = 6
        bar.orientation = .horizontal
        for (icon, label, action) in [
            ("chevron.left", "Back", #selector(back)),
            ("chevron.right", "Forward", #selector(forward)),
            ("arrow.clockwise", "Reload", #selector(reload))
        ] {
            let button = NSButton(image: NSImage(systemSymbolName: icon, accessibilityDescription: label)!,
                                  target: self, action: action)
            button.isBordered = false
            button.toolTip = label
            button.widthAnchor.constraint(equalToConstant: 23).isActive = true
            bar.addArrangedSubview(button)
        }
        address.font = .systemFont(ofSize: 12)
        address.isBezeled = true
        address.bezelStyle = .roundedBezel
        address.placeholderString = "Enter a URL"
        address.toolTip = "Select address  ⌘L"
        address.delegate = self
        address.target = self
        address.action = #selector(go)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(address)
        let external = NSButton(image: NSImage(systemSymbolName: "arrow.up.right.square",
            accessibilityDescription: "Open in Default Browser")!, target: self, action: #selector(openExternal))
        external.isBordered = false
        external.toolTip = "Open in Default Browser"
        external.widthAnchor.constraint(equalToConstant: 23).isActive = true
        bar.addArrangedSubview(external)
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.isInspectable = true
        urlObserver = web.observe(\.url, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.recordLocation() }
        }
        titleObserver = web.observe(\.title, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                guard let self, let title = self.web.title, !title.isEmpty else { return }
                self.workspace?.send(["--from", self.pane.id, "title", "--", String(title.prefix(160))])
            }
        }
        web.underPageBackgroundColor = NSColor(white: 0.12, alpha: 1)
        status.maximumNumberOfLines = 4
        status.lineBreakMode = .byWordWrapping
        status.textColor = .secondaryLabelColor
        status.alignment = .center
        for item in [bar, web, status] {
            item.translatesAutoresizingMaskIntoConstraints = false
            addSubview(item)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            bar.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            bar.heightAnchor.constraint(equalToConstant: 28),
            web.leadingAnchor.constraint(equalTo: leadingAnchor),
            web.trailingAnchor.constraint(equalTo: trailingAnchor),
            web.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 5),
            web.bottomAnchor.constraint(equalTo: bottomAnchor),
            status.centerYAnchor.constraint(equalTo: centerYAnchor),
            status.centerXAnchor.constraint(equalTo: centerXAnchor),
            status.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.8)
        ])
        address.stringValue = pane.source
        route.start { [weak self] message in
            guard let self else { return }
            if let message { self.status.stringValue = message }
            else if !self.persistedURL.isEmpty { self.load(self.persistedURL) }
            else { self.status.stringValue = "Enter an address to start browsing." }
        }
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { uploadPanel?.cancel(nil) }
        if window != nil, workspace?.newBrowser == pane.id { workspace?.focusView(pane.id) }
    }

    func focus() {
        if workspace?.takeAddressFocus(pane.id) == true { selectAddress() }
        else if address.currentEditor() == nil { window?.makeFirstResponder(web) }
    }

    func selectAddress() { address.selectText(nil) }

    func controlTextDidEndEditing(_ notification: Notification) {
        // Keep a partially typed address intact through redirects. Once the
        // user leaves the field, show the real page even if editing was cancelled.
        DispatchQueue.main.async { [weak self] in self?.recordLocation() }
    }

    func stop(preserving: Bool) {
        uploadPanel?.cancel(nil)
        if preserving { recordLocation() }
        urlObserver?.invalidate()
        titleObserver?.invalidate()
        route.stop()
        web.stopLoading()
    }

    @objc private func go() {
        load(address.stringValue, entered: true)
    }

    private func load(_ value: String, entered: Bool = false) {
        guard route.available else { return }
        guard let target = route.target(value) else {
            status.stringValue = "Enter an HTTP or HTTPS address without credentials."
            return
        }
        if entered { window?.makeFirstResponder(web) }
        status.stringValue = "Loading \(value)…"
        web.load(URLRequest(url: target))
    }
    @objc private func openExternal() {
        guard let url = web.url, ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func back() { web.goBack() }
    @objc private func forward() { web.goForward() }
    @objc private func reload() {
        if web.url == nil { go() }
        else { web.reload() }
    }

    private func recordLocation() {
        guard let url = web.url else { return }
        guard let value = route.logical(url.absoluteString) else {
            if address.currentEditor() == nil { address.stringValue = url.absoluteString }
            return
        }
        if address.currentEditor() == nil { address.stringValue = value }
        if value != persistedURL {
            persistedURL = value
            workspace?.send(["--from", pane.id, "navigate", value])
        }
    }
    // On macOS WebKit treats an absent open-panel delegate as a cancelled upload.
    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void) {
        guard let host = webView.window, host.attachedSheet == nil, uploadPanel == nil,
              !webView.isHiddenOrHasHiddenAncestor else {
            completionHandler(nil)
            return
        }
        let document = documentID
        let panel = NSOpenPanel()
        panel.canChooseFiles = !parameters.allowsDirectories
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canCreateDirectories = false
        if !frame.securityOrigin.host.isEmpty {
            panel.message = "Choose what to share with \(frame.securityOrigin.host)"
        }
        uploadPanel = panel
        panel.beginSheetModal(for: host) { [weak self] response in
            self?.uploadPanel = nil
            guard response == .OK, let self, self.documentID == document,
                  self.web.window === host, !self.web.isHiddenOrHasHiddenAncestor else {
                completionHandler(nil)
                return
            }
            completionHandler(panel.urls)
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        status.stringValue = ""
        documentID = UUID()
        uploadPanel?.cancel(nil)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { status.stringValue = error.localizedDescription }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        status.stringValue = ""
        recordLocation()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { status.stringValue = error.localizedDescription }
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
        if action.navigationType == .linkActivated, action.modifierFlags.contains(.command),
           let url = action.request.url, let address = route.logical(url.absoluteString) {
            workspace?.send(["--from", pane.id, "tab", "browser", "--value", address])
            decisionHandler(.cancel)
        } else { decisionHandler(.allow) }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // Drive and other sites routinely use target=_blank for ordinary
        // results. Keep the pane's history, request body and SSH route.
        guard navigationAction.targetFrame == nil, let url = navigationAction.request.url,
              ["http", "https"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        if navigationAction.modifierFlags.contains(.command),
           let address = route.logical(url.absoluteString) {
            workspace?.send(["--from", pane.id, "tab", "browser", "--value", address])
        } else {
            webView.load(navigationAction.request)
        }
        return nil
    }
}
