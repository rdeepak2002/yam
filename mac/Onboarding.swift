import SwiftUI

/// Keep the permission view out of the view tree until setup is finished.
/// Existing profiles already have a workspace and skip this introduction.
struct Startup: View {
    let workspace: Workspace
    @State private var ready: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _ready = State(initialValue: workspace.settings.onboardingComplete == true ||
            FileManager.default.fileExists(atPath: Paths.root.appendingPathComponent("workspace.json").path))
    }

    var body: some View {
        if ready {
            PermissionGate(workspace: workspace)
        } else {
            Onboarding(workspace: workspace) { ready = true }
        }
    }
}

private struct Onboarding: View {
    @ObservedObject var workspace: Workspace
    let complete: () -> Void
    @State private var step = 0
    @State private var home = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                Group {
                    switch step {
                    case 0: welcome
                    case 1: preferences
                    default: migration
                    }
                }.id(step).transition(.opacity)
                if let error = workspace.error {
                    Text(error).foregroundStyle(Ink.amber)
                }
                HStack {
                    if step > 0 {
                        Button("Back") { step -= 1 }
                        Spacer()
                    }
                    Button(["Get Started", "Continue", "Review Permissions"][step]) {
                        if step < 2 { step += 1 }
                        else { finish() }
                    }.buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
                        .disabled(step == 1 && (Settings.startPage(home) == nil || workspace.settings.editor?.valid == false))
                }
                HStack(spacing: 6) {
                    ForEach(0..<3) { index in
                        Capsule().fill(index == step ? Ink.blue : Ink.border).frame(width: index == step ? 20 : 7, height: 7)
                    }
                }.accessibilityElement().accessibilityLabel("Step \(step + 1) of 3")
            }.frame(width: step == 0 ? 616 : 490).padding(36)
                .background(Ink.base, in: RoundedRectangle(cornerRadius: 20))
                .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Ink.border))
                .padding(.vertical, 50).frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: step)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .background(LinearGradient(colors: [Ink.selected.opacity(0.45), Ink.chrome], startPoint: .topLeading, endPoint: .bottomTrailing))
        .foregroundStyle(Ink.text).ignoresSafeArea()
        .onAppear {
            home = workspace.settings.browserURL ?? ""
            withAnimation(reduceMotion ? nil : .spring(duration: 0.8, bounce: 0.28)) { appeared = true }
        }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            ZStack {
                ForEach([-1, 1], id: \.self) { side in
                    Image(systemName: side == 1 ? "globe" : "terminal")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(Ink.accent).frame(width: 78, height: 60)
                        .background(Ink.selected, in: RoundedRectangle(cornerRadius: 12))
                        .rotationEffect(.degrees(appeared ? Double(side * 9) : 0))
                        .offset(x: appeared ? CGFloat(side * 86) : 0)
                }
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 116, height: 116)
                    .scaleEffect(appeared ? 1 : 0.75)
            }.accessibilityHidden(true).scaleEffect(0.75).frame(height: 80)
            Text("Welcome to YAM").font(.system(size: 30, weight: .bold))
            Text("Keep agents, terminals and live apps together.\nStart on your Mac or connect to another machine over SSH.")
                .foregroundStyle(Ink.muted).multilineTextAlignment(.center).lineSpacing(4)
            let name = ThemeStore.shared.dark ? "blender-dark" : "blender-light"
            if let url = Bundle.main.url(forResource: name, withExtension: "png"),
               let preview = NSImage(contentsOf: url) {
                Image(nsImage: preview).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Ink.border))
                    .shadow(color: .black.opacity(0.11), radius: 10, y: 5)
                    .offset(y: appeared ? 0 : 12).opacity(appeared ? 1 : 0)
                    .accessibilityLabel("A live Blender viewport and a Rust terminal in one split")
                    .padding(.top, 6).frame(maxHeight: 304)
            }
        }
    }

    private var preferences: some View {
        let theme = Binding(get: { workspace.settings.theme ?? Theme() }, set: { workspace.settings.theme = $0 })
        return VStack(alignment: .leading, spacing: 15) {
            Text("Make YAM yours").font(.title.bold())
            Text("You can change these choices later in Settings.").foregroundStyle(Ink.muted)
            Picker("Theme", selection: theme.style) {
                ForEach(Style.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Picker("Appearance", selection: theme.appearance) {
                ForEach([Appearance.light, .dark, .system], id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Divider()
            WorkspaceDefaults(workspace: workspace, home: $home)
            Divider()
            Toggle("Show agent notifications", isOn: Binding(get: { workspace.settings.notifications ?? true },
                                                               set: { workspace.settings.notifications = $0 }))
            Toggle("Play a sound", isOn: Binding(get: { workspace.settings.sounds ?? true },
                                                 set: { workspace.settings.sounds = $0 }))
                .disabled(workspace.settings.notifications == false)
        }
    }

    private var migration: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Bring your work with you").font(.title.bold())
            MigrationPrompt()
            Divider()
            Label("Next up", systemImage: "lock.shield").fontWeight(.medium)
            Text("Choose which app integrations to enable. You can use terminals, the editor and the built-in browser without granting any of these permissions.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func finish() {
        guard let address = Settings.startPage(home) else { return }
        workspace.error = nil
        var options = workspace.settings
        options.browserURL = address.isEmpty ? nil : address
        options.defaultPanel = options.defaultPanel ?? "selector"
        options.onboardingComplete = true
        workspace.settings = options
        if workspace.error == nil { complete() }
    }
}

struct MigrationPrompt: View {
    @State private var copied = false
    @State private var expanded = false
    private static let instructions = Bundle.main.url(forResource: "migrate-herdr", withExtension: "md")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Copy sessions from Herdr (optional)", systemImage: "square.on.square").fontWeight(.medium)
            Text("Paste this prompt into a local agent after setup. It asks the agent to show a plan first, copy your layout and fork supported conversations. Original sessions stay in Herdr. Live processes can’t be copied.")
                .fixedSize(horizontal: false, vertical: true).foregroundStyle(Ink.muted)
            if let prompt = Self.instructions {
                HStack {
                    Button(copied ? "Copied" : "Copy Agent Prompt") {
                        NSPasteboard.general.clearContents()
                        copied = NSPasteboard.general.setString(prompt, forType: .string)
                    }
                    Button(expanded ? "Hide Prompt" : "View Prompt") { expanded.toggle() }.buttonStyle(.link)
                }
                if expanded {
                    ScrollView {
                        Text(prompt).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }.frame(height: 150).padding(8).background(Ink.chrome, in: RoundedRectangle(cornerRadius: 6))
                }
                Text("Also available in Settings → General. Nothing is imported during setup.")
                    .font(.callout).foregroundStyle(Ink.muted)
            } else {
                Text("The prompt is missing from this build. See docs/migrate-herdr.md in the YAM repository.")
            }
        }
    }
}
