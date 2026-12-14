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
        let old = "esc to interrupt\n" + String(repeating: "history\n", count: 12)
        precondition(AgentActivity(message: "", category: AgentActivity.category(old)) == .idle)
    }
}
