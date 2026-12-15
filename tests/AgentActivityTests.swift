import Foundation

@main
struct AgentActivityTests {
    static func main() {
        let test = AgentActivity.category("cargo test\nWorking · esc to interrupt")
        precondition(test == "test")
        precondition(AgentActivity(message: "", category: test) == .working)
        precondition(AgentActivity(message: "Run this command?", category: test) == .waiting)
        precondition(AgentActivity(message: "Codex finished its turn", category: test) == .done)
        let prompt = AgentActivity.category("Allow once\nEsc to cancel")
        precondition(AgentActivity(message: "", category: prompt) == .waiting)
        let narrow = "● Calling blender…\n✻ Julienning… (6s · thought for 3s)\n❯\n▶▶ auto mode on · esc to …"
        precondition(AgentActivity.category(narrow) == "working")
        precondition(AgentActivity.category("✳ Thinking… (1m 3s)") == "working")
        precondition(AgentActivity.category("✻ Worked for 9s · done 4:44 PM\n❯") == "idle")
        precondition(AgentActivity.category("• Calling blender…\n❯") == "idle")
        let old = "esc to interrupt\n" + String(repeating: "history\n", count: 12)
        precondition(AgentActivity(message: "", category: AgentActivity.category(old)) == .idle)
    }
}
