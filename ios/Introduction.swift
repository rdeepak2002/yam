import SwiftUI

/// A local playground. No network, Mac pairing or camera access during the tour.
struct Introduction: View {
    let start: () -> Void
    let demo: () -> Void
    @State private var page = 0
    @State private var selected = 0
    @State private var checked = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.palette) private var palette
    private let titles = ["Your workspace, on the go", "Answer an agent", "Bring your Mac along"]
    private let descriptions = [
        "Tap a panel to switch terminals. On a wide screen you can keep two from the same space side by side.",
        "See when an agent needs you. Try the sample below. On your Mac, you choose which panels accept input.",
        "Install YAM on your Mac, choose the terminals to share and scan a code. Use Wi-Fi at home or Tailscale on the go."
    ]

    var body: some View {
        GeometryReader { area in
            ScrollView {
                VStack(spacing: 24) {
                    HStack {
                        Button("Back", systemImage: "chevron.left") { move(-1) }
                            .opacity(page == 0 ? 0 : 1).disabled(page == 0)
                        Spacer()
                        Button("Skip", action: start).opacity(page == 2 ? 0 : 1).disabled(page == 2)
                    }
                    VStack(spacing: 15) {
                        Text("YAM MOBILE").tracking(2).font(.caption.bold()).foregroundStyle(.tint)
                        Text(titles[page]).font(.largeTitle.bold()).fixedSize(horizontal: false, vertical: true)
                        Text(descriptions[page]).foregroundStyle(Color(hex: palette.muted))
                            .fixedSize(horizontal: false, vertical: true)
                    }.multilineTextAlignment(.center).id(page)
                    sample.padding(20).frame(maxWidth: .infinity, minHeight: 185)
                        .background(Color(hex: palette.base), in: RoundedRectangle(cornerRadius: 22))
                        .overlay(RoundedRectangle(cornerRadius: 22).stroke(Color(hex: palette.border)))
                        .shadow(color: .black.opacity(0.05), radius: 16, y: 8)
                    HStack(spacing: 7) {
                        ForEach(titles.indices, id: \.self) { step in
                            Capsule().fill(Color(hex: step == page ? palette.blue : palette.border))
                                .frame(width: step == page ? 22 : 7, height: 7)
                        }
                    }.accessibilityElement().accessibilityLabel("Step \(page + 1) of 3")
                    Button {
                        if page == 2 { start() } else { move(1) }
                    } label: {
                        Text(page == 2 ? "Pair with a Mac" : "Continue").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                    Button(action: demo) { Label("Try Offline Demo", systemImage: "play.circle") }
                }.padding(24).frame(maxWidth: 494)
                    .frame(maxWidth: .infinity, minHeight: area.size.height)
            }.background(Color(hex: palette.chrome).ignoresSafeArea())
        }
    }

    private func move(_ delta: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { page = min(2, max(0, page + delta)) }
    }

    @ViewBuilder private var sample: some View {
        switch page {
        case 0:
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    ProjectMark(id: "04", name: "Soundstage", size: 28)
                    Text("Soundstage").font(.headline)
                }
                Picker("Example panel", selection: $selected) {
                    Text("Audio engine").tag(0)
                    Text("Mix review").tag(1)
                }.pickerStyle(.segmented)
                Text(selected == 0 ? "❯ cargo test --lib\n✓ 4 tests passed" : "❯ git diff --stat\nsrc/mixer.rs    +6  −2")
                    .font(.system(.subheadline, design: .monospaced)).lineSpacing(5)
            }
        case 1:
            VStack(alignment: .leading, spacing: 14) {
                Label("Mix review · Codex", systemImage: checked ? "checkmark.circle.fill" : "bell.fill")
                    .foregroundStyle(Color(hex: checked ? palette.green : palette.amber)).font(.headline)
                Text(checked ? "All four mixer tests passed." : "I adjusted the limiter. Should I run the mixer tests?")
                Button(checked ? "Reset example" : "Run sample tests") { checked.toggle() }.buttonStyle(.bordered)
            }
        default:
            VStack(spacing: 18) {
                Image(systemName: "macbook.and.iphone").font(.system(size: 44)).foregroundStyle(.tint)
                Link("Get YAM for Mac ↗", destination: Guide.home).font(.headline)
                Link("Read the setup guide ↗", destination: Guide.setup)
            }
        }
    }
}
