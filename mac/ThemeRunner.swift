import CryptoKit
import SwiftUI

struct ThemeScript: Codable, Equatable {
    let path, digest: String
    static let skyport = ThemeScript(path: "builtin:skyport", digest: "")
    var name: String { self == .skyport ? "Skyport" : URL(fileURLWithPath: path).lastPathComponent }

    @MainActor static func choose() throws -> ThemeScript? {
        let panel = NSOpenPanel()
        panel.title = "Choose a trusted custom theme"
        panel.message = "Custom themes run Python code and can read files and control YAM as your account. Choose a script only after reviewing it and its dependencies."
        panel.prompt = "Trust and Run"
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard url.pathExtension == "py", info.isRegularFile == true, let bytes = info.fileSize, bytes <= 1024 * 1024
        else { throw ProjectError("Choose a Python file under 1 MiB.") }
        let hash = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        return ThemeScript(path: url.path, digest: hash)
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

/// One trusted process, one outstanding response. Collapse intermediate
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
    private var input: FileHandle?
    private var timeout: Task<Void, Never>?
    private var pending: ThemeInput?
    private var previous: ThemeInput?
    private var buffer = Data()

    func refresh(_ workspace: Workspace) {
        guard let state = workspace.state else { return }
        self.workspace = workspace
        let desired = workspace.settings.theme?.script
        if desired != script {
            stop()
            script = desired
            issue = nil
            workspace.applyPalette()
            guard let desired else { return }
            do { try launch(desired) }
            catch { fail(error.localizedDescription); return }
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
        scene = nil
        buffer.removeAll()
    }

    private func fail(_ message: String) {
        stop()
        issue = message
        workspace?.applyPalette()
    }

    private func launch(_ script: ThemeScript) throws {
        let resources = Bundle.main.resourceURL!
        let path = script == .skyport ? resources.appendingPathComponent("skyport.py").path : script.path
        guard script == .skyport || (path.hasPrefix("/") && script.digest.count == 64)
            else { throw ProjectError("Select this theme again to confirm its source.") }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let python = resources.appendingPathComponent("Runtime/bin/python3").path
        let interpreter = FileManager.default.isExecutableFile(atPath: python) ? python : "python3"
        process.arguments = [interpreter, "-I", "-B", "-u", resources.appendingPathComponent("theme_host.py").path,
                             path, script.digest]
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
        guard buffer.count <= 2 * 1024 * 1024 + 1 else { fail("The theme response exceeded 2 MiB."); return }
        guard buffer.last == 10 else { return }
        timeout?.cancel()
        timeout = nil
        defer { buffer.removeAll(keepingCapacity: true) }
        do {
            struct Failure: Decodable { let error: String }
            if let error = try? JSONDecoder().decode(Failure.self, from: buffer) { fail(error.error); return }
            let data = try JSONDecoder().decode(SceneData.self, from: buffer)
            if pending == nil {
                scene = try AnimatedScene(data)
                workspace?.applyPalette()
            }
            submit()
        } catch { fail("Invalid theme output. " + error.localizedDescription) }
    }
}
