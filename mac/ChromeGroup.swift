import Foundation

/// Only tabs actually viewed in this pane or explicitly created during restore
/// enter the group. A native tab switch never transfers ownership to YAM.
struct ChromeGroup: Codable, Equatable {
    struct Page: Codable, Equatable {
        var id: Int
        var address: String?
        var created: Bool
        var tunneled: Bool
    }

    var pages: [Page] = []
    var active = 0

    static func safeAddress(_ address: String) -> String? {
        if ["chrome://newtab/", "chrome://new-tab-page/", "about:blank", ""].contains(address) { return "" }
        guard let url = URL(string: address), ["https", "http"].contains(url.scheme?.lowercased()),
              url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url.absoluteString
    }

    /// An extension can replace the new tab page. Never use a page's
    /// title alone when Chrome reports a regular document URL.
    static func isNewTab(document: String?, title: String?) -> Bool {
        if let document, !document.isEmpty, safeAddress(document) == "" { return true }
        guard document?.isEmpty != false || document?.hasPrefix("chrome-extension://") == true,
              let title else { return false }
        return title == "New Tab" || title == "New Tab - Google Chrome" || title.hasPrefix("New Tab - Google Chrome - ")
    }

    mutating func observe(order: [Int], selected: Int, address: String?, tunneled: Bool) {
        guard selected > 0, order.contains(selected) else { return }
        let prior = pages
        pages = order.compactMap { id -> Page? in
            let old = prior.first { $0.id == id }
            if id != selected { return old }
            return Page(id: id, address: address, created: old?.created ?? false, tunneled: tunneled)
        }
        active = pages.firstIndex { $0.id == selected } ?? 0
    }

    var selected: Page? { pages.indices.contains(active) ? pages[active] : nil }

    /// Reuse exact live IDs, including duplicates with the same URL. If the
    /// window disappeared, recreate only safe pages and preserve relative order.
    func plan(live: [Int], newWindow: Bool) -> ChromeGroup {
        var result = ChromeGroup()
        for (index, page) in pages.enumerated() {
            var copy = page
            if newWindow || !live.contains(page.id) {
                guard page.address != nil, newWindow || page.created else { continue }
                copy.id = 0
                copy.created = true
            }
            if index <= active { result.active = result.pages.count }
            result.pages.append(copy)
        }
        return result
    }
}
