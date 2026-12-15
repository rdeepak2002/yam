import SwiftUI

// One atlas per active release. Parse once off the main thread. The script
// comes exclusively from the signed application bundle, never from a theme.
actor QuestEngine {
    let payload: Data
    private var atlas: QuestStage.Atlas?
    private var source: String?
    init(_ payload: Data) { self.payload = payload }

    func plan(_ party: QuestParty, width: Int) throws -> QuestStage {
        try Task.checkCancellation()
        if atlas == nil { atlas = try QuestStage.Atlas(payload: payload) }
        if source == nil, let url = Bundle.main.url(forResource: "quest", withExtension: "js") {
            source = try String(contentsOf: url, encoding: .utf8)
        }
        guard let source, let atlas else { throw QuestStage.Invalid() }
        return try QuestStage(script: source, atlas: atlas, party: party, width: width)
    }
}

struct QuestView: View {
    let scene: AnimatedScene
    let runner: ThemeRunner
    let engine: QuestEngine
    let party: QuestParty
    @State private var stage: QuestStage?
    @State private var epoch = Date()
    @State private var holding = false
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    private struct Request: Equatable {
        let party: QuestParty
        let width: Int
        let engine: ObjectIdentifier
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let logWidth = width >= 720 && !party.members.isEmpty ? max(300, width - 1024) : 0
            let strip = width - logWidth
            let request = Request(party: party, width: min(512, max(200, Int(strip / 2))), engine: ObjectIdentifier(engine))
            TimelineView(.animation(minimumInterval: 0.09, paused: reduced || runner.suspended || holding || stage == nil)) { clock in
                let ms = reduced ? 0 : max(0, Int(clock.date.timeIntervalSince(epoch) * 1000))
                HStack(spacing: 0) {
                    Canvas { context, size in
                        let offset = ((size.width - 1024) / 2).rounded()
                        if let backdrop = scene.strips.first?.frames.first {
                            context.draw(backdrop, in: CGRect(x: offset, y: 0, width: 1024, height: 72))
                            if offset > 0 {
                                for x in stride(from: offset, to: 0, by: -1024) {
                                    for left in [x - 1024, size.width - x] {
                                        context.draw(backdrop, in: CGRect(x: left, y: 0, width: 1024, height: 72))
                                    }
                                }
                            }
                        }
                        if let stage { context.withCGContext { stage.draw($0, ms: ms, width: size.width) } }
                    }.frame(width: strip).clipped()
                    if logWidth > 0, let stage {
                        let lines = stage.messages(ms: ms)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(lines[0]).foregroundStyle(Ink.blue).lineLimit(1).minimumScaleFactor(0.8)
                            if lines.count > 1 {
                                Text(lines[1]).foregroundStyle(Ink.text).lineLimit(2).minimumScaleFactor(0.85)
                                    .layoutPriority(1)
                            }
                            if lines.count > 2 {
                                ViewThatFits(in: .horizontal) {
                                    Text(lines[2]).fixedSize().foregroundStyle(Ink.muted)
                                    EmptyView()
                                }
                            }
                        }
                        .font(.custom("Galmuri9", size: 12))
                        .help(lines.joined(separator: "\n"))
                        .padding(.horizontal, 10)
                        .frame(width: logWidth, height: 72, alignment: .leading).background(Ink.chrome)
                    }
                }
            }
            .task(id: request) {
                if party.members.isEmpty { stage = nil; return }
                // Retain elapsed time across continuous resizing. Debounce
                // expensive re-planning while the divider is being dragged.
                do {
                    if stage != nil { try await Task.sleep(for: .milliseconds(100)) }
                    let next = try await engine.plan(party, width: request.width)
                    try Task.checkCancellation()
                    if rendered != party { epoch = Date() }
                    rendered = party
                    stage = next
                } catch is CancellationError {} catch {
                    if !Task.isCancelled { runner.fallbackFromQuest(engine) }
                }
            }
            .onHover { hovered = $0 }
            .task(id: [party.members.contains { $0.st == "working" }, hovered]) {
                holding = false
                if !hovered && !party.members.contains(where: { $0.st == "working" }) {
                    try? await Task.sleep(for: .seconds(60))
                    if !Task.isCancelled { holding = true }
                }
            }
        }
        .frame(height: 72).clipped()
    }

    @State private var rendered: QuestParty?
}
