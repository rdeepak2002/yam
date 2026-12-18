import Foundation

@main
struct ChromeGroupTests {
    static func main() {
        let demo = "https://example.org/demo?q=1#part"
        let first = ChromeGroup.Page(id: 7, address: demo, created: true, tunneled: true)
        var group = ChromeGroup(pages: [first])
        group.observe(order: [6, 7, 8], selected: 8, address: demo, tunneled: false)
        precondition(group.pages.map(\.id) == [7, 8])
        precondition(group.pages.map(\.created) == [true, false])
        precondition(group.selected?.id == 8)
        let relaunch = group.plan(live: [6, 8], newWindow: false)
        precondition(relaunch.pages.map(\.id) == [0, 8])
        precondition(relaunch.selected?.id == 8)
        precondition(relaunch.pages[0].tunneled)
        group.observe(order: [8, 7, 6], selected: 7, address: demo, tunneled: true)
        precondition(group.active == 1 && group.pages[0].id == 8)
        let fresh = group.plan(live: [], newWindow: true)
        precondition(fresh.pages.count == 2 && fresh.pages.allSatisfy { $0.created && $0.id == 0 })
        precondition(fresh.active == 1 && fresh.selected?.tunneled == true)
        group.observe(order: [6, 7], selected: 7, address: demo, tunneled: true)
        precondition(group.pages == [first] && group.active == 0)
        for invalid in ["file:///private/data", "javascript:void(0)", "http://person:secret@example.org"] {
            precondition(ChromeGroup.safeAddress(invalid) == nil)
        }
        precondition(ChromeGroup.safeAddress(demo) == demo)
        precondition(ChromeGroup.safeAddress("chrome://newtab/") == "")
        for document in ["chrome://newtab/", "chrome://new-tab-page/", "about:blank"] {
            precondition(ChromeGroup.isNewTab(document: document, title: nil))
        }
        let extensionPage = "chrome-extension://test/newtab.html"
        let customTitle = "New Tab - Google Chrome - Work"
        precondition(ChromeGroup.isNewTab(document: extensionPage, title: customTitle))
        precondition(ChromeGroup.isNewTab(document: nil, title: "New Tab"))
        precondition(!ChromeGroup.isNewTab(document: demo, title: customTitle))
        precondition(!ChromeGroup.isNewTab(document: extensionPage, title: "Other extension"))
        precondition(!ChromeGroup.isNewTab(document: nil, title: nil))
        precondition(!ChromeGroup.isNewTab(document: "", title: "Form"))
        print("Chrome group reconstruction, ownership, order, selection and URL checks passed")
    }
}
