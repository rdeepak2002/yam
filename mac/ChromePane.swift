import AppKit

/// Coordinates the Chrome window and its tab strip with a single YAM pane.
/// Chrome IDs live on this Mac. Only the logical preview URL crosses SSH.
@MainActor
final class ChromePane {
    private let pane: Node
    private weak var workspace: Workspace?
    private let route: PreviewRoute?
    private var original: Int?
    private var group: ChromeGroup
    private var title = ""
    private var knownTabs = Set<Int>()

    init(_ pane: Node, workspace: Workspace, route: PreviewRoute?) {
        self.pane = pane
        self.workspace = workspace
        self.route = route
        group = workspace.settings.leases?[pane.id]?.group ?? ChromeGroup()
    }

    func isLive(_ source: WindowSource) throws -> Bool {
        guard let browser = source.browserWindow, let tab = source.tabID else { return false }
        if let lease = workspace?.settings.leases?[pane.id], lease.owner == nil { return false }
        let live = try Chrome.snapshot(in: browser).order
        return live.contains(tab) || group.pages.contains { live.contains($0.id) }
    }

    private func target(_ page: ChromeGroup.Page) throws -> String {
        guard let address = page.address else { throw AttachError(reason: "Reattach this Chrome tab from the picker.") }
        if page.tunneled {
            guard let target = route?.target(address) else { throw AttachError(reason: "Waiting for the preview connection.") }
            return target.absoluteString
        }
        return address
    }

    private func save(_ item: WindowSource) {
        guard var lease = SourceLease(item) else { return }
        lease.group = group
        workspace?.record(lease, for: pane.id)
    }

    func open(_ address: String?, in view: NSView) async throws -> WindowSource {
        var plan = group.plan(live: [], newWindow: true)
        if plan.pages.isEmpty {
            let url = address.flatMap(ChromeGroup.safeAddress)
            guard let url else { throw AttachError(reason: "Reattach the Chrome tab to restore this page.") }
            plan.pages = [.init(id: 0, address: url, created: true, tunneled: pane.via != nil)]
        }
        let item = try await Chrome.open(target(plan.pages[0]), in: view)
        guard let id = item.tabID else { throw AttachError(reason: "Chrome did not return a tab ID.") }
        original = nil
        plan.pages[0].id = id
        group = plan
        save(item)
        return item
    }

    func connect(_ item: inout WindowSource, reconnectTunnel: Bool) throws {
        guard let browser = item.browserWindow, let tab = item.tabID else { return }
        let live = try Chrome.snapshot(in: browser)
        if original == nil { original = live.active }
        if group.pages.isEmpty {
            group.pages = [.init(id: tab, address: item.page, created: false, tunneled: false)]
        }
        group = group.plan(live: live.order, newWindow: false)
        for index in group.pages.indices {
            let page = group.pages[index]
            if page.id == 0 {
                let next = group.pages.dropFirst(index + 1).first { $0.id > 0 }
                group.pages[index].id = try Chrome.add(target(page), in: browser, before: next?.id)
                save(item)
            } else if reconnectTunnel && page.tunneled && page.created {
                _ = try Chrome.select(page.id, in: browser)
                try Chrome.navigate(target(page), tab: page.id, in: browser)
            }
        }
        guard let selected = group.selected else { throw AttachError(reason: "Reattach the Chrome tab.") }
        _ = try Chrome.select(selected.id, in: browser)
        knownTabs = Set(live.order + group.pages.map(\.id))
        item.tabID = selected.id
        title = ""
        save(item)
    }

    /// Return true only on creation of a new foreground blank tab.
    func sample(_ item: inout WindowSource) throws -> Bool {
        guard let browser = item.browserWindow else { return false }
        let snapshot = try Chrome.snapshot(in: browser)
        let fresh = !knownTabs.contains(snapshot.active)
        knownTabs = Set(snapshot.order)
        if !group.pages.isEmpty && !group.pages.contains(where: { snapshot.order.contains($0.id) }) {
            throw AttachError(reason: "The last attached Chrome tab closed.")
        }
        let logical = route?.logical(snapshot.url)
        let current = logical ?? ChromeGroup.safeAddress(snapshot.url) ?? (snapshot.title == "New Tab" ? "" : nil)
        let old = group
        group.observe(order: snapshot.order, selected: snapshot.active, address: current,
                      tunneled: logical != nil && pane.via != nil)
        if group != old { save(item) }
        if !snapshot.title.isEmpty && snapshot.title != title {
            title = snapshot.title
            workspace?.send(["--from", pane.id, "caption", "--", String(title.prefix(160))])
        }
        item.tabID = snapshot.active
        if route == nil { item.page = current }
        else if let logical, !logical.isEmpty, logical != old.selected?.address {
            workspace?.send(["--from", pane.id, "navigate", logical])
        }
        return fresh && current == ""
    }

    func release(_ item: WindowSource) {
        guard let tab = item.tabID, let browser = item.browserWindow,
              let original, original != tab, workspace?.settings.leases?[pane.id]?.owner != nil else { return }
        _ = try? Chrome.select(original, in: browser, onlyIf: tab)
    }
}
