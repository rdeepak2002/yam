import CryptoKit
import AppKit
import JavaScriptCore
import zlib

// Only coarse activity and a stable character number cross the planner boundary.
// Text from the terminal is never evaluated or sent to the animation engine.
struct QuestParty: Encodable, Equatable, Sendable {
    struct Member: Encodable, Equatable, Sendable {
        let cat: Int
        let st, key: String
        let own: Bool
        var kinds: [String]
    }
    let scene, tab: String
    let night: Bool
    let pick: Int
    var members: [Member]
    static let scenes = ["dawn-flowers", "lakeside-town", "mage-library", "autumn-road",
                         "snow-north", "meteor-night", "night"]
    static func cat(_ pane: String) -> Int {
        SHA256.hash(data: Data(pane.utf8)).prefix(4).reduce(0) { $0 * 256 + Int($1) } % 12
    }

    // Match Herdr's five-minute activity history and minute-long replan delay.
    // Streaming text or switching tools should never restart the first wave.
    struct History {
        private var seen = [String: [(kind: String, at: Date)]]()
        private var planned: QuestParty?
        private var since = Date.distantPast
        mutating func update(tab: String, focus: String, slot: Int, tasks: [(String, String)],
                             now: Date = Date()) -> QuestParty {
            let hour = Calendar.current.component(.hour, from: now)
            var input = QuestParty(scene: scenes[slot % scenes.count], tab: tab, night: hour >= 22 || hour < 7,
                                   pick: Int(now.timeIntervalSince1970 / 1200), members: [])
            seen = seen.filter { $0.value.contains { now.timeIntervalSince($0.at) < 300 } }
            for (id, activity) in tasks {
                let status = ["idle": "idle", "waiting": "blocked", "done": "done"][activity] ?? "working"
                let kind = ["working": "think", "web": "fly"][activity] ?? activity
                var kinds = [kind]
                if status == "working" {
                    var recent = (seen[id] ?? []).filter { now.timeIntervalSince($0.at) < 300 }
                    if let i = recent.firstIndex(where: { $0.kind == kind }) { recent[i].at = now }
                    else { recent.append((kind, now)) }
                    seen[id] = recent
                    let actions = recent.map(\.kind).filter { $0 != "think" }
                    if !actions.isEmpty { kinds = Array(actions.suffix(4)) }
                }
                input.members.append(Member(cat: QuestParty.cat(id), st: status, key: id, own: focus == id, kinds: kinds))
            }
            if input.members.count > 4 {
                func rank(_ m: Member) -> Int { m.own ? 0 : ["working", "blocked"].contains(m.st) ? 1 : 2 }
                let keep = input.members.indices.sorted { rank(input.members[$0]) < rank(input.members[$1]) }.prefix(4)
                input.members = keep.sorted().map { input.members[$0] }
            }
            if let old = planned, old.scene == input.scene, old.tab == input.tab, old.night == input.night,
               old.pick == input.pick, old.members.elementsEqual(input.members, by: {
                   $0.key == $1.key && $0.st == $1.st && $0.own == $1.own
               }), input == old || now.timeIntervalSince(since) < 60 { return old }
            planned = input
            since = now
            return input
        }
    }
}

struct QuestStage: Sendable {
    struct Timeline: Decodable {
        struct Item: Decodable {
            let sheet: String
            let x, y, ms: Int
            let frames: [[Int]?]
        }
        let width, step: Int
        let mode: String
        let title: [String]
        let log: [[String]]
        let items: [Item]
    }
    private struct Sheet: Decodable {
        let width, count: Int
        let compressed: Data
        init(from decoder: Decoder) throws {
            var row = try decoder.unkeyedContainer()
            width = try row.decode(Int.self)
            let height = try row.decode(Int.self)
            count = try row.decode(Int.self)
            guard (1...256).contains(width), height == 64, (1...400).contains(count) else { throw Invalid() }
            compressed = try row.decode(Data.self)
        }
    }
    struct Invalid: Error {}
    struct Atlas: Sendable {
        let images: [String: CGImage]
        init(payload: Data) throws {
            guard let manifest = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let sheets = manifest["sheets"] as? [String: Any] else { throw Invalid() }
            var images = [String: CGImage]()
            var budget = 80 * 1024 * 1024
            for name in ["mochi", "tiger", "earl", "butter", "hazel", "shadow", "sakura", "pumpkin",
                         "pudding", "pepper", "biscuit", "nori", "special", "monsters", "props", "fx"] {
                guard let entry = sheets[name] else { throw Invalid() }
                let sheet = try JSONDecoder().decode(Sheet.self, from: JSONSerialization.data(withJSONObject: entry))
                let height = sheet.count * 64
                let length = sheet.width * height * 4
                budget -= length
                guard budget >= 0 else { throw Invalid() }
                var result = Data(count: length)
                var actual = uLongf(length)
                let code = result.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
                    sheet.compressed.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                        uncompress(dest.bindMemory(to: Bytef.self).baseAddress, &actual,
                                   src.bindMemory(to: Bytef.self).baseAddress, uLong(src.count))
                    }
                }
                guard code == Z_OK, actual == length, let provider = CGDataProvider(data: result as CFData),
                      let image = CGImage(width: sheet.width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: sheet.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { throw Invalid() }
                images[name] = image
            }
            self.images = images
        }
    }
    struct Sprite: Sendable {
        let image: CGImage
        let box: CGRect
    }
    let timeline: Timeline
    private let tracks: [[[Sprite]]]
    init(script: String, atlas: Atlas, party: QuestParty, width: Int) throws {
        let input = try JSONSerialization.jsonObject(with: JSONEncoder().encode(party))
        guard let context = JSContext() else { throw Invalid() }
        context.evaluateScript(script)
        guard context.exception == nil, let stage = context.objectForKeyedSubscript("questStage"),
              let result = stage.call(withArguments: [input, min(512, max(200, width))]),
              result.isString, let text = result.toString() else { throw Invalid() }
        timeline = try JSONDecoder().decode(Timeline.self, from: Data(text.utf8))
        var cache = [String: [Int: CGImage]]()
        tracks = try timeline.items.map { item in
            guard let source = atlas.images[item.sheet], item.ms > 0, !item.frames.isEmpty else { throw Invalid() }
            return try item.frames.map { frame in
                guard let frame else { return [] }
                var x = item.x
                return try stride(from: 0, to: frame.count, by: 2).map { index in
                    let n = frame[index]
                    guard index + 1 < frame.count, n >= 0, n < source.height / 64 else { throw Invalid() }
                    let crop = CGRect(x: 0, y: n * 64, width: source.width, height: 64)
                    guard let image = cache[item.sheet]?[n] ?? source.cropping(to: crop) else { throw Invalid() }
                    cache[item.sheet, default: [:]][n] = image
                    defer { x += frame[index+1] }
                    return Sprite(image: image, box: CGRect(x: x * 2, y: item.y * 2, width: image.width, height: 64))
                }
            }
        }
    }

    // One shared clock governs the two gauges, monster, damage numbers and
    // projectiles. Only the current poses reach the graphics context.
    func draw(_ ctx: CGContext, ms: Int, width: CGFloat) {
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.clip(to: CGRect(x: 0, y: 0, width: width, height: 72))
        let scale = min(1, width / CGFloat(timeline.width * 2))
        ctx.translateBy(x: 0, y: 36 * (1 - scale))
        ctx.scaleBy(x: scale, y: scale)
        for (i, item) in timeline.items.enumerated() {
            for sprite in tracks[i][(ms / item.ms) % tracks[i].count] {
                ctx.saveGState()
                ctx.translateBy(x: sprite.box.minX, y: sprite.box.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(sprite.image, in: CGRect(origin: .zero, size: sprite.box.size))
                ctx.restoreGState()
            }
        }
        ctx.restoreGState()
    }

    func messages(ms: Int) -> [String] {
        let step = ms / timeline.step
        let title = timeline.title.isEmpty ? timeline.mode.capitalized : timeline.title[step % timeline.title.count]
        // In camp and victory the second track is the cast list. The
        // activity names the cat and the sidebar already shows the party.
        let tracks = timeline.log.prefix(timeline.mode == "battle" ? 2 : 1)
        return [title] + tracks.filter { !$0.isEmpty }.map { $0[step % $0.count] }.filter { !$0.isEmpty }
    }
}
