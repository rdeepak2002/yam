import AppKit

@main
struct QuestStageTests {
    static func main() throws {
        let args = CommandLine.arguments
        let js = try String(contentsOfFile: args[1], encoding: .utf8)
        let envelope = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[2]))) as! [String: Any]
        let atlas = try QuestStage.Atlas(payload: Data(base64Encoded: envelope["payload"] as! String)!)
        var history = QuestParty.History()
        let instant = Date(timeIntervalSince1970: 1800000042)
        func input(_ task: String, _ elapsed: Double) -> QuestParty {
            history.update(tab: "one", focus: "pane", slot: 0, tasks: [("pane", task)], now: instant.addingTimeInterval(elapsed))
        }
        let first = input("working", 0)
        precondition(first == input("write", 32))
        precondition(input("write", 61).members[0].kinds == ["write"])
        precondition(input("waiting", 62).members[0].st == "blocked")
        precondition(input("done", 63).members[0].st == "done")
        for i in 0..<12 {
            var group = first
            group.members = (0...i%4).map { n in
                .init(cat: (i+n)%12, st: "working", key: "pane-\(n)", own: n == 0,
                      kinds: [["cast", "write"], ["build", "test"], ["think"], ["summon", "fly"]][n])
            }
            let stage = try QuestStage(script: js, atlas: atlas, party: group, width: [200, 345, 512][i%3])
            let t = stage.timeline
            precondition(t.step == 90 && t.mode == "battle")
            for title in ["Wave 1/3", "Wave 2/3", "Boss"] { precondition(t.title.contains { $0.contains(title) }) }
            precondition(t.log[0].contains { $0.contains("cleared all three") })
            let canvas = CGContext(data: nil, width: t.width*2, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for n in t.title.indices {
                canvas.clear(CGRect(x: 0, y: 0, width: t.width*2, height: 72))
                stage.draw(canvas, ms: n*t.step, width: CGFloat(t.width * 2))
            }
            print(i, "rendered", t.title.count, "steps at", t.width)
        }
        for status in ["idle", "waiting", "done"] {
            let stage = try QuestStage(script: js, atlas: atlas, party: input(status, 64), width: 400)
            precondition(stage.timeline.mode == (status == "done" ? "victory" : "camp"))
            precondition(stage.messages(ms: 0).count == 2)
        }
    }
}
