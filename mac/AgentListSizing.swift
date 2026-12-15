import Foundation

/// Heights refer to the scrollable rows only. A small window temporarily
/// limits the user's choice without changing what gets saved to disk.
struct AgentListSizing {
    static let header: CGFloat = 33
    static let divider: CGFloat = 9
    static let spacing: CGFloat = 2
    static let row: CGFloat = 48
    static let portraitRow: CGFloat = 60
    static let spacesReserve: CGFloat = 96 // One themed space and its first tab.

    let minimum: CGFloat
    let maximum: CGFloat
    let automatic: CGFloat

    init(available: CGFloat, rows: [CGFloat]) {
        maximum = max(0, available - Self.header - Self.divider - Self.spacesReserve)
        minimum = min(maximum, rows.max() ?? 0)
        var fit: CGFloat = 0
        for row in rows.prefix(4) {
            let next = fit + (fit == 0 ? 0 : Self.spacing) + row
            guard next <= maximum else { break }
            fit = next
        }
        automatic = min(maximum, max(fit, rows.first ?? 0))
    }

    func height(_ preference: CGFloat?) -> CGFloat {
        guard let preference, preference.isFinite else { return automatic }
        return min(maximum, max(minimum, preference))
    }
}
