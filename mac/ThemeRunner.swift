import CryptoKit
import SwiftUI

struct ThemeScript: Codable, Equatable {
    let path, digest: String
    var publisher: ThemePublisher?
    static let whisker = ThemeScript(path: "builtin:whisker-quest", digest: "", publisher: .whisker)
    var name: String { self == .whisker ? "Whisker Quest" : publisher?.repository ?? URL(fileURLWithPath: path).lastPathComponent }
    var cache: URL? { publisher.map { Paths.root.appending(path: $0.cacheName) } }

    @MainActor static func choose() throws -> ThemeScript? {
        let panel = NSOpenPanel()
        panel.title = "Choose a custom theme"
        panel.message = "Select a local .py drawing script or a signed .yam package. Local scripts stay pinned to the file you select."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let data = try ThemePackage.read(url)
        if url.pathExtension == "py", data.count <= 65536 {
            return ThemeScript(path: url.path, digest: ThemePackage.digest(data))
        }
        guard url.pathExtension == "yam" else { throw ProjectError("Select a .yam package or .py script up to 64 KiB.") }
        let package = try ThemePackage(data)
        let source = package.publisher
        let alert = NSAlert()
        alert.messageText = "Follow \(source.repository) on GitHub?"
        alert.informativeText = "YAM checks for updates on launch while this theme is active. Verify this publisher key with the author first.\n\n" + source.publicKey.base64EncodedString()
        alert.addButton(withTitle: "Follow Theme")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let file = Paths.root.appending(path: "source-" + source.cacheName)
        if let prior = try? ThemePackage(ThemePackage.read(file), pinned: source), prior.release > package.release {
            throw ProjectError("You already have a newer release from this publisher.")
        }
        try data.write(to: file, options: .atomic)
        return ThemeScript(path: file.path, digest: "", publisher: source)
    }

    func installed() throws -> ThemePackage? {
        guard let publisher, let cache else { return nil }
        let url = self == .whisker ? Bundle.main.resourceURL!.appending(path: "whisker-quest.yam") : URL(fileURLWithPath: path)
        let bundled = try? ThemePackage(ThemePackage.read(url), pinned: publisher)
        let saved = try? ThemePackage(ThemePackage.read(cache), pinned: publisher)
        guard let best = [saved, bundled].compactMap({ $0 }).max(by: { $0.release < $1.release }) else {
            throw ThemePackage.Invalid()
        }
        return best
    }
}

private struct ThemeInput: Encodable, Equatable {
    struct Agent: Encodable, Equatable {
        let id, name: String
        let attention: Bool
    }
    var action: String?
    let dark: Bool
    let space, tab, focus: String
    let tabs, panes: Int
    let agents: [Agent]

    @MainActor init(_ workspace: Workspace, _ state: WorkspaceSnapshot) {
        dark = ThemeStore.shared.dark
        space = state.active
        tab = state.tab.id
        focus = state.pane.id
        tabs = state.space.tabs.count
        let leaves = state.space.tabs.flatMap { $0.root.leaves }
        panes = leaves.count
        agents = leaves.compactMap { pane in
            guard let name = workspace.agents[pane.id] else { return nil }
            return Agent(id: pane.id, name: name, attention: !pane.message.isEmpty)
        }
    }
}

/// One isolated process, one outstanding response. Collapse intermediate
/// focus changes while the script is busy and retain the most recent state.
@MainActor @Observable
final class ThemeRunner {
    private(set) var scene: AnimatedScene?
    private(set) var start = Date()
    var suspended = false
    private(set) var issue: String?
    private weak var workspace: Workspace?
    private var script: ThemeScript?
    private var process: Process?
    private var loadTask: Task<Void, Never>?
    private var installed: ThemePackage?
    private var candidate: ThemePackage?
    private var payloadURL: URL?
    private(set) var status: String?

    private var input: FileHandle?
    private var timeout: Task<Void, Never>?
    private var pending: ThemeInput?
    private var previous: ThemeInput?
    private var buffer = Data()

    func refresh(_ workspace: Workspace) {
        guard let state = workspace.state else { return }
        self.workspace = workspace
        var desired = workspace.settings.theme?.script
        if desired?.path == "builtin:skyport" { desired = .whisker }
        if desired != script {
            stop()
            script = desired
            issue = nil
            workspace.applyPalette()
            guard let desired else { return }
            loadTask = Task { [weak self] in
                do {
                    let package = try await Task.detached { try desired.installed() }.value
                    guard !Task.isCancelled, let self else { return }
                    self.installed = package
                    try self.launch(desired, package)
                    self.refresh(workspace)
                    guard let package else { return }
                    self.status = "Release \(package.release) · Checking GitHub…"
                    let update = try await package.publisher.latest(after: package.release)
                    guard !Task.isCancelled else { return }
                    self.status = "Release \(package.release) · Up to date"
                    if let update {
                        self.endProcess()
                        self.candidate = update
                        try self.launch(desired, update)
                        self.refresh(workspace)
                    }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    if let package = self.installed, self.process != nil, self.candidate == nil {
                        self.status = "Release \(package.release) · Couldn’t check for updates"
                    } else {
                        self.fail(error.localizedDescription)
                    }
                }
            }
        }
        guard process != nil else { return }
        let new = ThemeInput(workspace, state)
        guard new != previous else { return }
        previous = new
        pending = new
        submit()
    }

    func action(_ id: String) {
        guard var input = previous, timeout == nil else { return }
        input.action = id
        pending = input
        submit()
    }

    func stop() {
        loadTask?.cancel()
        loadTask = nil
        installed = nil
        candidate = nil
        status = nil
        scene = nil
        endProcess()
    }

    private func endProcess() {
        if let payloadURL { try? FileManager.default.removeItem(at: payloadURL) }
        payloadURL = nil
        timeout?.cancel()
        timeout = nil
        try? input?.close()
        input = nil
        if let process {
            (process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }
        process = nil
        previous = nil
        pending = nil
        buffer.removeAll()
    }

    private func fail(_ message: String) {
        if candidate != nil, let installed, let script, let workspace {
            endProcess()
            candidate = nil
            do {
                try launch(script, installed)
                status = "Release \(installed.release) · Skipped invalid update"
                refresh(workspace)
                return
            } catch {}
        }
        stop()
        issue = message
        workspace?.applyPalette()
    }

    private func launch(_ script: ThemeScript, _ package: ThemePackage?) throws {
        let resources = Bundle.main.resourceURL!
        var path = script.path, digest = script.digest
        if let package {
            // Pass exactly the bytes that CryptoKit verified. Never parse the
            // unsigned envelope a second time in a different JSON decoder.
            let file = Paths.root.appending(path: UUID().uuidString + ".yam")
            try package.payload.write(to: file, options: .withoutOverwriting)
            payloadURL = file
            path = file.path
            digest = ThemePackage.digest(package.payload)
        }
        guard path.hasPrefix("/") && digest.count == 64 else { throw ProjectError("Select this theme again.") }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let python = resources.appendingPathComponent("Runtime/bin/python3").path
        let interpreter = FileManager.default.isExecutableFile(atPath: python) ? python : "python3"
        process.arguments = [interpreter, "-I", "-B", "-u", resources.appendingPathComponent("theme_host.py").path,
                             path, digest]
        process.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin",
                               "LC_CTYPE": "UTF-8"]
        process.currentDirectoryURL = Paths.root
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        self.process = process
        self.input = input.fileHandleForWriting
        start = Date()
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let chunk = handle.availableData
            if chunk.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, let process, self.process === process else { return }
                self.receive(chunk)
            }
        }
    }

    private func submit() {
        guard timeout == nil, let pending, let input else { return }
        self.pending = nil
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            self?.fail("The theme took longer than five seconds to respond.")
        }
        do { try input.write(contentsOf: JSONEncoder().encode(pending) + Data([10])) }
        catch { fail(error.localizedDescription) }
    }

    private func receive(_ bytes: Data) {
        guard !bytes.isEmpty else { fail("Custom theme stopped. Check the script and Python installation."); return }
        buffer.append(bytes)
        guard buffer.count <= 6 * 1024 * 1024 + 1 else { fail("The theme response exceeded 6 MiB."); return }
        guard buffer.last == 10 else { return }
        timeout?.cancel()
        timeout = nil
        defer { buffer.removeAll(keepingCapacity: true) }
        do {
            struct Failure: Decodable { let error: String }
            if let error = try? JSONDecoder().decode(Failure.self, from: buffer) { fail(error.error); return }
            let data = try JSONDecoder().decode(SceneData.self, from: buffer)
            if pending == nil {
                let next = try AnimatedScene(data)
                if let candidate, let cache = script?.cache {
                    try candidate.bytes.write(to: cache, options: .atomic)
                    installed = candidate
                    self.candidate = nil
                    status = "Release \(candidate.release) · Updated"
                }
                if let payloadURL { try? FileManager.default.removeItem(at: payloadURL) }
                payloadURL = nil
                scene = next
                issue = nil
                workspace?.applyPalette()
            }
            submit()
        } catch { fail("Invalid theme output. " + error.localizedDescription) }
    }
}
