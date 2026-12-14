import Foundation

/// Cosmetic hints only. Completion and approval notifications have their
/// own authoritative hooks. A stopped spinner must never imply success.
enum ThemeActivity {
    private static let tasks: [(String, [String])] = [
        ("test", ["cargo test", "pytest", "npm test", "testing"]),
        ("build", ["cargo build", "xcodebuild", "compiling", "building"]),
        ("git", ["git ", "commit"]), ("install", ["install", "downloading"]),
        ("delete", ["deleting", "removing", "rm -"]),
        ("web", ["fetching", "https://", "web search"]),
        ("search", ["searching", "grep ", "rg "]),
        ("write", ["editing", "writing", "patch"]), ("read", ["reading", "exploring"])
    ]

    static func category(_ visible: String) -> String {
        let lines = visible.lowercased().split(separator: "\n").suffix(24)
        let tail = lines.suffix(10).joined(separator: "\n")
        if ["allow once", "enter to confirm", "yes, i trust", "do you want to proceed"].contains(where: tail.contains) {
            return "waiting"
        }
        guard ["esc to interrupt", "esc to stop", "esc to cancel", "ctrl+c to interrupt"].contains(where: tail.contains)
            else { return "idle" }
        for line in lines.reversed() {
            if let found = tasks.first(where: { $0.1.contains(where: line.contains) }) { return found.0 }
        }
        return "working"
    }
}
