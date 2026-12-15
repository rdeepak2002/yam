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
        return try install(ThemePackage(data))
    }

    @MainActor static func install(_ package: ThemePackage) throws -> ThemeScript? {
        let source = package.publisher
        let alert = NSAlert()
        alert.messageText = "Install \(source.repository) · Release \(package.release)?"
        alert.informativeText = "Automatic updates are off. Verify the signing key with the author before trusting this publisher.\n\n" + source.publicKey.base64EncodedString()
        alert.addButton(withTitle: "Install Theme")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let file = Paths.root.appending(path: "source-" + source.cacheName)
        if let prior = try? ThemePackage(ThemePackage.read(file), pinned: source), prior.release > package.release {
            throw ProjectError("You already have a newer release from this publisher.")
        }
        try package.bytes.write(to: file, options: .atomic)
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
        let id, name, tab, activity: String
        let attention: Bool
    }
    var questStage = false
    let turn, spaceIndex, spaceSlot: Int
    var action: String?
    let dark: Bool
    let space, tab, focus: String
    let tabs, panes: Int
    let agents: [Agent]
    struct Location: Encodable, Equatable {
        let id: String
        let slot: Int
    }
    let spaces: [Location]
    let sidebarAgents: [Agent]

    @MainActor init(_ workspace: Workspace, _ state: WorkspaceSnapshot, activity: [String: String], turn: Int) {
        dark = ThemeStore.shared.systemDark
        space = state.active
        tab = state.tab.id
        focus = state.pane.id
        tabs = state.space.tabs.count
        spaceIndex = state.spaces.firstIndex { $0.id == state.active } ?? 0
        spaceSlot = state.space.theme_slot ?? spaceIndex
        panes = state.space.tabs.reduce(0) { $0 + $1.root.leaves.count }
        spaces = state.spaces.enumerated().map { Location(id: $1.id, slot: $1.theme_slot ?? $0) }
        var active = [Agent](), other = [Agent]()
        for location in state.spaces {
            for tab in location.tabs {
                for pane in tab.root.leaves {
                    guard let name = workspace.agents[pane.id] else { continue }
                    let pending = !pane.message.isEmpty
                    let event = pane.message.hasSuffix("finished its turn") ? "done" : "waiting"
                    let agent = Agent(id: pane.id, name: name, tab: tab.id,
                                      activity: pending ? event : activity[pane.id] ?? "idle", attention: pending)
                    if location.id == state.active { active.append(agent) }
                    else { other.append(agent) }
                }
            }
        }
        agents = active
        sidebarAgents = active + other
        self.turn = agents.contains { $0.tab == state.tab.id &&
            !["idle", "done", "waiting"].contains($0.activity) } ? turn : 0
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
    private(set) var checking = false
    private(set) var questEngine: QuestEngine?
    private(set) var party: QuestParty?
    private var history = QuestParty.History()

    func fallbackFromQuest(_ engine: QuestEngine) {
        guard engine === questEngine, let workspace else { return }
        questEngine = nil
        party = nil
        status = "Whisker Quest · Using the compatibility animation"
        refresh(workspace)
    }

    private var turn = 0
    private var updateTask: Task<Void, Never>?

    private var input: FileHandle?
    private var timeout: Task<Void, Never>?
    private var pending: ThemeInput?
    private var previous: ThemeInput?
    private var buffer = Data()

    func advance(_ workspace: Workspace) {
        guard process != nil else { return }
        turn += 1
        refresh(workspace)
    }

    func refresh(_ workspace: Workspace, reinstall: Bool = false) {
        guard let state = workspace.state else { return }
        self.workspace = workspace
        var desired = workspace.settings.theme?.active
        if desired?.path == "builtin:skyport" { desired = .whisker }
        if reinstall || desired != script {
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
                    self.status = "Release \(package.release)"
                    if workspace.settings.theme?.autoUpdate == true { self.update() }
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.fail(error.localizedDescription)
                }
            }
        }
        guard process != nil else { return }
        var new = ThemeInput(workspace, state, activity: workspace.agentTasks, turn: questEngine == nil ? turn : 0)
        if questEngine != nil {
            new.questStage = true
            let members = new.agents.filter { $0.tab == new.tab }.map { ($0.id, $0.activity) }
            let next = history.update(tab: new.tab, focus: new.focus, slot: new.spaceSlot, tasks: members)
            if party != next { party = next }
        }
        guard new != previous else { return }
        previous = new
        pending = new
        submit()
    }

    func update() {
        guard let package = installed, let script, let cache = script.cache, !checking, candidate == nil else { return }
        checking = true
        let version = "Release \(package.release)"
        status = version + " · Checking GitHub…"
        updateTask = Task { [weak self] in
            defer { if !Task.isCancelled { self?.checking = false } }
            do {
                let stamp = cache.appendingPathExtension("etag")
                let record = try? String(contentsOf: stamp, encoding: .utf8).components(separatedBy: "\n")
                let digest = ThemePackage.digest(package.bytes)
                let tag = record?.first == digest && record?.count == 2 ? record?.last : nil
                let result = try await ThemePublisher.download(package.publisher.repository, pinned: package.publisher, tag: tag)
                guard !Task.isCancelled, let self, let workspace = self.workspace else { return }
                if let result, result.release > package.release {
                    self.endProcess()
                    self.candidate = result
                    try self.launch(script, result)
                    self.refresh(workspace)
                } else {
                    if let result, result.bytes == package.bytes, let tag = result.tag {
                        try? (digest + "\n" + tag).write(to: stamp, atomically: true, encoding: .utf8)
                    }
                    self.status = version + " · Up to date"
                }
            } catch {
                guard !Task.isCancelled, let self else { return }
                if self.candidate != nil { self.fail(error.localizedDescription) }
                else { self.status = version + " · " + error.localizedDescription }
            }
        }
    }

    func action(_ id: String) {
        guard var input = previous, timeout == nil else { return }
        input.action = id
        pending = input
        submit()
    }

    func stop() {
        turn = 0
        updateTask?.cancel()
        updateTask = nil
        checking = false
        loadTask?.cancel()
        loadTask = nil
        installed = nil
        history = QuestParty.History()
        questEngine = nil
        party = nil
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
        if let package, package.publisher == .whisker, package.release >= 7 {
            questEngine = QuestEngine(package.payload)
        } else { questEngine = nil }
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
                    if let tag = candidate.tag {
                        let record = ThemePackage.digest(candidate.bytes) + "\n" + tag
                        try? record.write(to: cache.appendingPathExtension("etag"), atomically: true, encoding: .utf8)
                    }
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
