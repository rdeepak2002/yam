import AppKit
import WebKit

@MainActor
final class BrowserView: NSView, WKNavigationDelegate, WKUIDelegate {
    let web = WKWebView()
    private let address = NSTextField()
    private let status = NSTextField(labelWithString: "")
    private let pane: Node
    private weak var workspace: Workspace?
    private var tunnel: Process?
    private var tunnelInput: Pipe?
    private var localPort: Int?
    private var failures = 0
    private var retry: Task<Void, Never>?
    private var titleObserver: NSKeyValueObservation?
    private var urlObserver: NSKeyValueObservation?
    private var persistedURL: String

    init(_ pane: Node, workspace: Workspace) {
        persistedURL = pane.source
        self.pane = pane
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
        if pane.via != nil { connect() }
        else if !pane.source.isEmpty { go() }
        else { status.stringValue = "Enter an address to start browsing." }
    }
    required init?(coder: NSCoder) { nil }

    func stop() {
        urlObserver?.invalidate()
        titleObserver?.invalidate()
        retry?.cancel()
        web.stopLoading()
        tunnel?.terminationHandler = nil
        try? tunnelInput?.fileHandleForWriting.close()
        if let tunnel, tunnel.isRunning { tunnel.terminate() }
        tunnel = nil
        tunnelInput = nil
    }

    private func connect() {
        guard let host = pane.via else { return }
        status.stringValue = "Connecting to \(host)…"
        let process = Process()
        process.executableURL = Paths.executable
        process.arguments = ["forward", pane.id]
        let output = Pipe()
        let input = Pipe()
        process.standardOutput = output
        process.standardInput = input
        self.tunnel = process
        self.tunnelInput = input
        process.terminationHandler = { [weak self] process in
            DispatchQueue.main.async {
                guard let self, self.tunnel === process else { return }
                self.localPort = nil
                self.failures += 1
                self.status.stringValue = "Disconnected from \(host). Retrying…"
                self.retry = Task { [weak self] in
                    let delay = min(30, 2 * (self?.failures ?? 1))
                    try? await Task.sleep(for: .seconds(delay))
                    if !Task.isCancelled { self?.connect() }
                }
            }
        }
        do {
            try process.run()
            Task { [weak self] in
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard line.hasPrefix("YAM_PORT="), let port = Int(line.dropFirst(9)) else { continue }
                    guard let self, self.tunnel === process else { return }
                    self.localPort = port
                    self.failures = 0
                    self.go()
                    return
                }
            }
        } catch { status.stringValue = error.localizedDescription }
    }

    @objc private func go() {
        let text = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, var url = URLComponents(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil else {
            status.stringValue = "Enter an HTTP or HTTPS address."
            return
        }
        if pane.via != nil && ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(url.host ?? "") {
            guard let localPort else { return }
            url.host = "127.0.0.1"
            url.port = localPort
        }
        guard let target = url.url else { return }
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
        guard var url = web.url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: true) }) else { return }
        guard ["http", "https"].contains(url.scheme?.lowercased()) else { return }
        if let localPort, url.port == localPort, url.host == "127.0.0.1",
           let origin = URLComponents(string: pane.source) {
            url.host = origin.host
            url.port = origin.port
        } else if pane.via != nil {
            // Do not turn an external redirect into a new SSH destination.
            address.stringValue = url.string ?? ""
            return
        }
        address.stringValue = url.string ?? ""
        if let value = url.string, value != persistedURL {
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
