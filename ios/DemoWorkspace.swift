import Foundation

/// Offline examples for anyone exploring YAM before installing the Mac app.
/// Text is matched against a small set of examples. Nothing goes to a shell.
struct DemoWorkspace {
    static let review = "review"
    private(set) var panes = [
        SharedPane(id: review, space: "Soundstage", name: "Mix review", machine: "Studio",
                   phase: "ready", agent: "Codex", alert: "Choose a check for the mixer", input: true,
                   spaceID: "04a", symbol: "hexagon"),
        SharedPane(id: "mix", space: "Soundstage", name: "Audio engine", machine: "Studio",
                   phase: "ready", agent: nil, alert: nil, input: true, spaceID: "04a", symbol: "terminal"),
        SharedPane(id: "lesson", space: "Interview Prep", name: "Mask tests", machine: "local",
                   phase: "ready", agent: nil, alert: nil, input: true, spaceID: "04b", symbol: "terminal"),
        SharedPane(id: "preview", space: "Field Notes", name: "Preview server", machine: "Trail Mac",
                   phase: "ready", agent: nil, alert: nil, input: false, spaceID: "02c", symbol: "terminal")
    ]

    private let checks = ["Run mixer tests", "Show the changes"]
    private var choice = 0
    private var results = [
        "mix": "studio ❯ cargo run --quiet\n\nPULSE  /  Pad mixer\n48 kHz   24 bit\n\n  Kick    ━━━━━━━━━━   −1.2 dB\n  Snare   ━━━━━━━━     −2.9 dB\n  Bass    ━━━━━━━━━    −2.2 dB\n  Synth   ━━━━━━━      −4.2 dB\n\n● Stereo output ready\n\nTry “test” or “help”.",
        "lesson": "attend ❯ python3 check.py\n\nCAUSAL ATTENTION\n\n     The   drum   beat\nThe  1.0     -      -\ndrum 0.4    0.6     -\nbeat 0.2    0.3    0.5\n\nTry “test” or “help”.",
        "preview": "trails ❯ python3 preview.py\n\nField Notes  /  Trail guide\n\n200   GET  /\n200   GET  /mirror-lake\n200   GET  /saved\n\nWatching for changes…"
    ]

    func output(for id: String) -> String {
        guard id == Self.review else { return results[id] ?? "" }
        return """
        › Check the mixer before we ship.

        ● I changed the limiter to cap the
          output at −3 dB. What should I
          check next?

        \(choice == 0 ? "›" : " ") \(checks[0])
        \(choice == 1 ? "›" : " ") \(checks[1])

        Use ↑ ↓ and Return, or type “test”.

        \(results[id] ?? "")
        """
    }

    mutating func apply(_ action: MobileRequest.Action, to id: String, text: String?) {
        guard let index = panes.firstIndex(where: { $0.id == id && $0.input }) else { return }
        let command: String
        switch action {
        case .up, .down:
            if id == Self.review { choice = 1 - choice }
            else { results[id] = "Previous check selected. Press Return to run it." }
            return
        case .escape:
            results[id] = "Check cancelled. Type “help” for options."
            return
        case .enter: command = id == Self.review && choice == 1 ? "diff" : "test"
        case .submit: command = text?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        case .key, .paste, .focus, .refresh, .open, .close, .closeTab, .attach: return
        }
        switch command {
        case "test", "cargo test", "pytest":
            results[id] = id == "lesson"
                ? "❯ pytest\n\n✓ No future tokens\n✓ Balanced rows\n✓ Correct shape\n\n3 passed"
                : "❯ cargo test\n\n✓ Half gain\n✓ Clip protection\n✓ Crossfade\n✓ Peak limit\n\n4 passed"
        case "diff", "git diff":
            results[id] = id == "lesson" ? "attention.py\n+ scores = mask(scores)"
                : "src/mixer.rs\n− peak = 1.0\n+ peak = 0.708"
        default:
            results[id] = "Offline examples\n  test   Run checks\n  diff   Show changes\n\nOther commands require your own Mac."
            return
        }
        if id == Self.review {
            let pane = panes[index]
            panes[index] = SharedPane(id: id, space: pane.space, name: pane.name, machine: pane.machine,
                phase: pane.phase, agent: pane.agent, alert: nil, input: true, spaceID: pane.spaceID, symbol: pane.symbol)
        }
    }
}
