import AppKit
import WebKit

@MainActor
final class BrowserView: NSView, WKNavigationDelegate, WKUIDelegate {
    let web = WKWebView()
    private let address = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let pane: Node
    private weak var workspace: Workspace?
    private let route: PreviewRoute
    private var titleObserver: NSKeyValueObservation?
    private var urlObserver: NSKeyValueObservation?
    private var persistedURL: String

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
        address.target = self
        address.action = #selector(go)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.addArrangedSubview(address)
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
                self.workspace?.send(["--from", self.pane.id, "title", String(title.prefix(160))])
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
            else if !self.address.stringValue.isEmpty { self.go() }
            else { self.status.stringValue = "Enter an address to start browsing." }
        }
    }
    required init?(coder: NSCoder) { nil }

    func stop(preserving: Bool) {
        if preserving { recordLocation() }
        urlObserver?.invalidate()
        titleObserver?.invalidate()
        route.stop()
        web.stopLoading()
    }

    @objc private func go() {
        guard route.available else { return }
        guard let target = route.target(address.stringValue) else {
            status.stringValue = "Enter an HTTP or HTTPS address without credentials."
            return
        }
        status.stringValue = "Loading \(address.stringValue)…"
        web.load(URLRequest(url: target))
    }
    @objc private func back() { web.goBack() }
    @objc private func forward() { web.goForward() }
    @objc private func reload() {
        if web.url == nil || !status.stringValue.isEmpty { go() }
        else { web.reload() }
    }

    private func recordLocation() {
        guard let url = web.url else { return }
        guard let value = route.logical(url.absoluteString) else {
            address.stringValue = url.absoluteString
            return
        }
        address.stringValue = value
        if value != persistedURL {
            persistedURL = value
            workspace?.send(["--from", pane.id, "navigate", value])
        }
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        status.stringValue = ""
        recordLocation()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { status.stringValue = error.localizedDescription }
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url {
            workspace?.send(["--from", pane.id, "tab", "browser", "--value", url.absoluteString])
        }
        return nil
    }
}
