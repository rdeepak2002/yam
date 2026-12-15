import Foundation

/// Use the same interpretation for the sidebar and the scene. Only a
/// completion hook can declare a turn finished. A stopped spinner is idle.
enum AgentActivity: String {
    case waiting = "Needs action"
    case working = "Working"
    case done = "Done"
    case idle = "Idle"

    init(message: String, category: String?) {
        if !message.isEmpty {
            self = message.hasSuffix("finished its turn") ? .done : .waiting
        } else {
            switch category {
            case "waiting": self = .waiting
            case nil, "idle": self = .idle
            default: self = .working
            }
        }
    }

    var priority: Int {
        switch self {
        case .waiting: 0
        case .done: 1
        case .working: 2
        case .idle: 3
        }
    }

    private static let tasks: [(String, [String])] = [
        ("test", ["cargo test", "pytest", "npm test", "testing"]),
        ("build", ["cargo build", "xcodebuild", "compiling", "building"]),
        ("git", ["git ", "commit"]), ("install", ["install", "downloading"]),
        ("delete", ["deleting", "removing", "rm -"]),
        ("web", ["fetching", "https://", "web search"]),
        ("search", ["searching", "grep ", "rg "]),
        ("write", ["editing", "writing", "patch"]), ("read", ["reading", "exploring"])
    ]

    // Narrow Claude panes truncate the escape hint. Anchor on the live
    // spinner and timer, excluding old “Worked for …” completion rows.
    private static let spinner = try! NSRegularExpression(
        pattern: #"(?m)^\s*[·✳✻✽✶✢✱∗✴*]\uFE0F?\s+\S[^\n]{0,74}(?:…|\.{3})\s*\(\s*(?:\d+[hms]\b|thinking\b|thought for\b)"#
    )

    static func category(_ visible: String) -> String {
        let lines = visible.lowercased().split(separator: "\n").suffix(24)
        let tail = lines.suffix(10).joined(separator: "\n")
        if ["allow once", "enter to confirm", "yes, i trust", "do you want to proceed", "would you like to run the following command"].contains(where: tail.contains) {
            return "waiting"
        }
        let active = spinner.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) != nil
        guard active || ["esc to interrupt", "esc to stop", "esc to cancel", "ctrl+c to interrupt"].contains(where: tail.contains)
            else { return "idle" }
        for line in lines.reversed() {
            if let found = tasks.first(where: { $0.1.contains(where: line.contains) }) { return found.0 }
        }
        return "working"
    }
}
