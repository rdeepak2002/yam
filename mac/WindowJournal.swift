import AppKit

/// A fitted window may outlive the YAM process. Store only what we need to
/// undo our changes, separately from settings and from authority to close.
@MainActor
final class WindowJournal {
    enum Parking: String, Codable { case application, window }

    struct Entry: Codable, Equatable {
        let identity: SourceLease
        let original: CGRect
        let applied: CGRect
        let parking: Parking?
    }

    private static let writes = DispatchQueue(label: "dev.yam.window-frames", qos: .utility)
    private static let url = Paths.root.appendingPathComponent("window-frames.json")
    private static var entries: [String: Entry] = {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }()

    private let pane: String
    private let identity: SourceLease

    init?(_ source: WindowSource, pane: String?) {
        guard let pane, let identity = SourceLease(source) else { return nil }
        self.pane = pane
        self.identity = identity
    }

    func previous(at frame: CGRect) -> Entry? {
        guard let saved = Self.entries[pane], saved.identity == identity,
              saved.applied.near(frame) else { return nil }
        return saved
    }

    func update(original: CGRect, applied: CGRect?, parking: Parking?) {
        let entry = applied == nil && parking == nil ? nil :
            Entry(identity: identity, original: original, applied: applied ?? original, parking: parking)
        guard Self.entries[pane] != entry else { return }
        Self.entries[pane] = entry
        Self.save()
    }

    // A user can close a restored tab without ever bringing it on screen.
    // No view will have been mounted to return that window on their behalf.
    static func release(keeping panes: Set<String>, settings: Settings) {
        for (id, saved) in entries where !panes.contains(id) {
            defer { if entries.removeValue(forKey: id) != nil { save() } }
            let identity = saved.identity
            guard settings.allowsLease(identity), let app = identity.owner else { continue }
            let source = WindowSource(window: identity.window, pid: identity.pid,
                                      application: app.localizedName ?? "", title: "",
                                      bundle: identity.bundle, tabID: nil,
                                      browserWindow: identity.browserWindow, started: identity.started)
            (try? WindowPlacement(source, pane: id))?.restore()
        }
    }

    static func flush() { writes.sync {} }

    private static func save() {
        // Window moves can arrive once per frame. Keep disk access off
        // the AppKit thread and preserve ordering through the last detach.
        writes.async { [entries, url] in
            if entries.isEmpty {
                try? FileManager.default.removeItem(at: url)
            } else {
                try? JSONEncoder().encode(entries).write(to: url, options: .atomic)
            }
        }
    }
}
