import Foundation

@main
struct TerminalLinkTests {
    static func main() {
        func link(_ text: String) -> TerminalLink? { TerminalLink(text, directory: "/work/project") }
        for address in ["https://example.org/a%20b?x=1&y=2#p", "http://[::1]:8080/test"] {
            precondition(link(address) == .web(URL(string: address)!))
        }
        precondition(link("file:///work/project/notes%201.pdf") == .projectFile("notes 1.pdf"))
        precondition(link("file://localhost/work/project/a.txt") == .projectFile("a.txt"))
        precondition(link("/work/project/foo%20bar.swift") == .projectFile("foo%20bar.swift"))
        for invalid in ["javascript:alert(1)", "data:text/plain,hi", "ssh://host", "https:///missing",
                        "https://user@host/path", "https://host/\n", "https://example.org\\@host",
                        "file://another/work/project/a", "file:///work/project2/foo", "file:///tmp/a.command",
                        "/work/project/../foo", "file:///work/project/%2e%2e/foo", "/work/project/.git/config",
                        "file:///work/project/%00foo", "file:///work/project//foo", "file:///work/project/"] {
            precondition(link(invalid) == nil, "Unexpected terminal link: \(invalid)")
        }
    }
}
