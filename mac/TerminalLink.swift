import Foundation

/// Terminal text and OSC 8 targets both come from the program running in the pane.
/// Never pass an arbitrary scheme or a local file to Launch Services.
enum TerminalLink: Equatable {
    case web(URL)
    case projectFile(String)

    init?(_ text: String, directory: String) {
        guard !text.contains("\\"), text.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: text), url.user == nil, url.password == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard let host = url.host, !host.isEmpty else { return nil }
            self = .web(url)
        case "file", nil:
            // Resolve only within the originating pane's project, on its machine.
            // The editor also checks for symlinks and non-regular files on read.
            guard ["", "localhost"].contains(url.host?.lowercased() ?? ""), url.port == nil,
                  directory.hasPrefix("/") else { return nil }
            // Ghostty can also supply a bare absolute path. Only decode URL escapes once.
            let path = url.isFileURL ? url.path(percentEncoded: false) : text
            let root = directory.hasSuffix("/") ? directory : directory + "/"
            guard path.hasPrefix(root), path.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            let relative = String(path.dropFirst(root.count))
            guard !relative.split(separator: "/", omittingEmptySubsequences: false)
                .contains(where: { ["", ".", "..", ".git"].contains($0) }) else { return nil }
            self = .projectFile(relative)
        default: return nil
        }
    }
}
