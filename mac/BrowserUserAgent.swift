import WebKit

/// Keep WebKit's native platform and engine tokens. Google Docs and similar
/// sites also look for a Safari-compatible release number and product token.
@MainActor
enum BrowserUserAgent {
    private static let installedName: String? = {
        guard let safari = Bundle(path: "/Applications/Safari.app"),
              safari.bundleIdentifier == "com.apple.Safari" else { return nil }
        return applicationName(
            version: safari.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            safariBuild: safari.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
            webKitBuild: Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }()

    static func applicationName(version: String?, safariBuild: String?, webKitBuild: String?) -> String? {
        guard let safariBuild, !safariBuild.isEmpty, safariBuild == webKitBuild, let version else { return nil }
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        // 605.1.15 is WebKit's frozen Mac compatibility token. Only advertise
        // the major and minor release of the Safari that shares this engine.
        return "Version/\(parts[0]).\(parts[1]) Safari/605.1.15"
    }

    static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if let installedName { config.applicationNameForUserAgent = installedName }
        return config
    }
}
