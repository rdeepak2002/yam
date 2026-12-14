import Foundation

/// One logical page, one replaceable SSH process, shared by both browser engines.
@MainActor
final class PreviewRoute {
    let pane: Node
    private var process: Process?
    private var input: Pipe?
    private var port: Int?
    private var failures = 0
    private var retry: Task<Void, Never>?
    private var changed: ((String?) -> Void)?

    init(_ pane: Node) { self.pane = pane }
    var available: Bool { pane.via == nil || port != nil }

    func start(_ callback: @escaping (String?) -> Void) {
        changed = callback
        if pane.via == nil { callback(nil) } else { connect() }
    }

    func stop() {
        changed = nil
        retry?.cancel()
        process?.terminationHandler = nil
        try? input?.fileHandleForWriting.close()
        if let process, process.isRunning { process.terminate() }
        process = nil
        input = nil
    }

    private func connect() {
        guard let host = pane.via else { return }
        changed?("Connecting to \(host)…")
        let next = Process()
        next.executableURL = Paths.executable
        next.arguments = ["forward", pane.id]
        let output = Pipe()
        let channel = Pipe()
        next.standardOutput = output
        next.standardInput = channel
        // SSH diagnostics may include hostnames and identity file paths.
        // The panel reports connection failures and the next retry itself.
        next.standardError = FileHandle.nullDevice
        process = next
        input = channel
        next.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.process === finished else { return }
                self.port = nil
                self.failures += 1
                let delay = min(30, 2 * self.failures)
                self.changed?("Waiting for \(host) · Retrying in \(delay)s")
                self.retry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    self?.connect()
                }
            }
        }
        do {
            try next.run()
            Task { [weak self] in
                for try await line in output.fileHandleForReading.bytes.lines {
                    guard line.hasPrefix("YAM_PORT="), let value = Int(line.dropFirst(9)) else { continue }
                    guard let self, self.process === next else { return }
                    self.port = value
                    self.failures = 0
                    self.changed?(nil)
                    return
                }
            }
        } catch { changed?(error.localizedDescription) }
    }

    func target(_ address: String) -> URL? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, var url = URLComponents(string: text.contains("://") ? text : "https://" + text),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        if pane.via != nil && ["localhost", "127.0.0.1", "0.0.0.0", "[::1]", "::1"].contains(url.host?.lowercased() ?? "") {
            // Each SSH process forwards one origin. A different remote service
            // needs its own preview instead of silently reusing this tunnel.
            guard let port, let origin = URLComponents(string: pane.source),
                  origin.scheme?.lowercased() == url.scheme?.lowercased(),
                  (origin.port ?? (origin.scheme == "https" ? 443 : 80)) ==
                    (url.port ?? (url.scheme == "https" ? 443 : 80)) else { return nil }
            url.host = "127.0.0.1"
            url.port = port
        }
        return url.url
    }

    func logical(_ address: String) -> String? {
        guard var url = URLComponents(string: address),
              ["http","https"].contains(url.scheme?.lowercased()),
              url.user == nil, url.password == nil else { return nil }
        if pane.via != nil {
            guard let port, url.port == port, url.host == "127.0.0.1",
                  let origin = URLComponents(string: pane.source) else { return nil }
            url.host = origin.host
            url.port = origin.port
        }
        return url.string
    }
}
