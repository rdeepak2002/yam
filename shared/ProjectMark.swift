import SwiftUI

extension Color {
    init(hex: Int) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct ProjectMark: View {
    let id, name: String
    var size: CGFloat = 23
    private static let tints = [0x8767CA, 0x32788B, 0x4674B6, 0xA26059, 0x667F3F]

    var body: some View {
        let parts = name.split { !$0.isLetter && !$0.isNumber }
        let letters = parts.count > 1 ? parts.prefix(2).compactMap(\.first).map(String.init).joined() : String(name.prefix(1))
        let index = Int(id.prefix(2), radix: 16) ?? 0
        let tint = Color(hex: Self.tints[index % Self.tints.count])
        Text(letters.uppercased()).font(.system(size: size * 0.48, weight: .semibold))
            .lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(.white).frame(width: size, height: size)
            .background(LinearGradient(colors: [tint, tint.opacity(0.74)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: size * 0.22))
            .accessibilityHidden(true)
    }
}
