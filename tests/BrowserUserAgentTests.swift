import WebKit

@main
struct BrowserUserAgentTests {
    @MainActor static func main() async throws {
        func name(_ version: String?, _ safari: String? = "123", _ engine: String? = "123") -> String? {
            BrowserUserAgent.applicationName(version: version, safariBuild: safari, webKitBuild: engine)
        }
        precondition(name("26.5.2") == "Version/26.5 Safari/605.1.15")
        precondition(name("18.6") == "Version/18.6 Safari/605.1.15")
        precondition(name("26.5", "123", "124") == nil)
        precondition(name("26.5", nil, nil) == nil)
        for bad in [nil, "", "26", "26.", "26..2", "+26.5", "26.4 beta", "26.5\r\nX-Test: value"] {
            precondition(name(bad) == nil)
        }

        NSApplication.shared.setActivationPolicy(.prohibited)
        let config = BrowserUserAgent.configuration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        let actual = try await view.evaluateJavaScript("navigator.userAgent") as! String
        precondition((view.customUserAgent ?? "").isEmpty && actual.contains("AppleWebKit/"))
        if let suffix = config.applicationNameForUserAgent, !suffix.isEmpty {
            precondition(actual.hasSuffix(suffix))
        }
        print("WebKit compatibility and fallback checks passed")
    }
}
