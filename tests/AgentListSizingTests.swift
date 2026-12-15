import Foundation

@main
struct AgentListSizingTests {
    static func main() {
        typealias Sizing = AgentListSizing
        let card = Sizing.portraitRow
        let plain = Sizing.row
        let pair = Sizing(available: 600, rows: [card, card])
        precondition(pair.height(nil) == 122)
        precondition(pair.height(-10) == 60)
        precondition(pair.height(.nan) == 122)
        precondition(pair.height(210) == 210)
        precondition(Sizing(available: 600, rows: []).height(nil) == 0)
        precondition(Sizing(available: 600, rows: [plain, plain]).height(nil) == 98)
        precondition(Sizing(available: 600, rows: [plain, card]).height(nil) == 110)
        let many = Array(repeating: card, count: 32)
        precondition(Sizing(available: 600, rows: many).height(nil) == 246)
        let reserved = Sizing.header + Sizing.divider + Sizing.spacesReserve
        for pixels in 0...1200 {
            let area = CGFloat(pixels)
            let sizing = Sizing(available: area, rows: many)
            let limit = max(0, area - reserved)
            for preference: CGFloat? in [nil, -1, 0, 24, 60, 173.5, 5000, .infinity] {
                let visible = sizing.height(preference)
                precondition(visible.isFinite && visible >= min(card, limit) && visible <= limit)
            }
            if limit >= card {
                precondition((sizing.height(nil) + 2).truncatingRemainder(dividingBy: 62) == 0)
            }
        }
        print("Agents sidebar fits complete rows and preserves space for navigation")
    }
}
