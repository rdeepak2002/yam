import Foundation

@main
struct MobileTerminalTextTests {
    static func main() {
        let esc = "\u{1b}["
        let gap = String(repeating: " ", count: 88)
        let rule = String(repeating: "─", count: 162)
        let welcome = """
        \(esc)38;2;215;119;87m╭─── Claude Code \(esc)90mv2.0.72\(esc)39m \(rule)╮
        │\(gap)│ \(esc)1mTips for getting started\(esc)0m │
        │ Welcome back! │ Open a folder. │
        │               │ \(rule) │
        │    * ▐\(esc)40m▛███▜\(esc)49m▌ *    │ Recent activity │
        │    * ▝▜█████▛▘ *   │ No recent activity │
        │    *  ▘▘ ▝▝  *    │     │
        │ Opus · Example    │     │
        │ Organization      │     │
        │ ~/Projects/星🚀    │     │
        ╰\(rule)╯
        """
        func visible(_ text: String) -> String {
            text.replacingOccurrences(of: "\u{1b}\\[[0-9;:]*m", with: "", options: .regularExpression)
        }
        let expected = """
        Claude Code v2.0.72
        Welcome back!
        Opus · Example
        Organization
        ~/Projects/星🚀

        Tips for getting started
        Open a folder.

        Recent activity
        No recent activity
        """
        let prompt = "\n\(rule)\n❯ \(esc)32mContinue?\(esc)0m\n\(rule)\n"
        let formatted = MobileTerminalText.prepare(welcome + prompt, agent: "Claude Code")
        precondition(visible(formatted) == expected + visible(prompt))
        precondition(formatted.hasSuffix(prompt))
        precondition(MobileTerminalText.prepare(formatted, agent: "Claude Code") == formatted)
        precondition(MobileTerminalText.prepare(welcome, agent: nil) == welcome)
        precondition(MobileTerminalText.prepare(welcome, agent: "Codex") == welcome)
        for sample in [String(welcome.dropLast()), welcome.replacingOccurrences(of: "Opus", with: "│ Opus"),
                       "╭─── Cost ───╮\n│ units │ 12 │\n╰────────────╯",
                       "    let s = \"? for shortcuts\(gap)here\"",
                       "+ code\(gap)here\n- code\(gap)there",
                       "⣀⣀\n⣀⣀\n⣀⣀\n⣀⣀\n⣀⣀\n⣀⣀\n",
                       "╭──╮", "", "──\n\n", String(repeating: " ", count: 32768)] {
            for agent in ["Claude Code", "Codex", "Pi"] {
                precondition(MobileTerminalText.prepare(sample, agent: agent) == sample)
            }
        }
        let codex = "╭───────╮\n│ >_ OpenAI Codex (v1) │\n│ directory: ~/game │\n╰───────╯"
        precondition(visible(MobileTerminalText.prepare(codex, agent: "Codex")) ==
                     ">_ OpenAI Codex (v1)\ndirectory: ~/game")
        let logo = String(repeating: "\(gap)⣀⣶⣴ ⣀⣀\n", count: 12)
        let start = "  >_ OpenAI Codex (v0.177)\n    ~/code\n\n"
        let full = start + logo + "\n› Review the file"
        let compact = MobileTerminalText.prepare(full, agent: "Codex")
        precondition(compact.contains("~/code") && !compact.contains("⣶") && compact.hasSuffix("› Review the file"))
        let art = start + logo + "  chart label\n"
        precondition(MobileTerminalText.prepare(art, agent: "Codex") == art)
        for (agent, status) in [("Pi", "4.5%/128k (auto)"), ("Codex", "← for agents · ? for shortcuts"),
                                ("Claude Code", "? for shortcuts")] {
            let warning = "\(esc)33mCheck settings\(esc)0m"
            let raw = "    let x = 1\(gap) // stay\n" + status + gap + warning + "\n"
            let out = MobileTerminalText.prepare(raw, agent: agent)
            precondition(out == "    let x = 1\(gap) // stay\n" + status + "  " + warning + "\n")
        }
        print("Mobile Claude, Codex and Pi layouts, unmodified prompts, tables and incomplete snapshots passed")
    }
}
