import SwiftUI

/// Local sample. Opening the welcome screen never requests a permission.
struct Introduction: View {
    let start: () -> Void
    let demo: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        GeometryReader { area in
            let wide = area.size.width >= 700 && !type.isAccessibilitySize
            ScrollView {
                Group {
                    if wide {
                        HStack(spacing: 40) {
                            VStack(alignment: .leading, spacing: 32) {
                                headline
                                actions
                            }
                            preview
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 28) {
                            headline
                            if !type.isAccessibilitySize && area.size.height > 530 { preview }
                            actions
                        }
                    }
                }
                .padding(wide ? 36 : 24)
                .frame(maxWidth: wide ? 960 : 470)
                .frame(maxWidth: .infinity, minHeight: area.size.height)
            }
            .background(Color(hex: palette.chrome).ignoresSafeArea())
        }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("YAM").font(.headline.weight(.heavy)).tracking(2).foregroundStyle(.tint)
            Text("Pick up where you left off.").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            Text("Follow your Mac’s terminals, reply to coding agents and see their work side by side.")
                .foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                ProjectMark(id: "04", name: "Soundstage", size: 28)
                Text("Soundstage").font(.headline)
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                Text("❯ cargo test --lib")
                Text("✓ 4 tests passed").foregroundStyle(Color(hex: palette.green))
            }.font(.system(.subheadline, design: .monospaced))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: palette.base), in: RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).stroke(Color(hex: palette.border)))
        .shadow(color: .black.opacity(0.045), radius: 16, y: 8)
        .accessibilityElement(children: .combine).accessibilityLabel("Sample terminal. Four tests passed.")
    }

    private var actions: some View {
        VStack(spacing: 8) {
            Button(action: start) {
                Text("Connect to a Mac").fontWeight(.semibold).frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
            Button("Try Offline Demo", action: demo).frame(minHeight: 44)
        }.multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}
