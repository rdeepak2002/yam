import SwiftUI
import CoreImage
import WebKit

enum AgentPanelAccess: String, Codable { case off, view, control }

struct AgentPanelRequest: Decodable {
    let token, source, target, operation: String
    let args: [String]
    let expires: TimeInterval
}

struct PanelActivity: View {
    @ObservedObject var tools: AgentPanelTools
    let workspace: Workspace

    var body: some View {
        if let activity = tools.activity {
            Button {
                workspace.settings.agentPanelAccess = .off
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "stop.circle.fill")
                    Text(activity).lineLimit(1).truncationMode(.tail)
                }
                .font(.callout).foregroundStyle(Ink.accent)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Ink.selected, in: Capsule())
            }
            .buttonStyle(.plain).frame(maxWidth: 250, alignment: .leading).layoutPriority(-1)
            .help("\(activity) · Click to turn off agent panel access in Settings → Agents")
            .accessibilityLabel("Stop agent panel access. \(activity)")
        }
    }
}

@MainActor
final class AgentPanelTools: ObservableObject {
    @Published private(set) var activity: String?
    private var clearActivity: Task<Void, Never>?
    private var generation = UUID()
    private var busy = Set<String>()

    // The screenshot is returned to its caller immediately. Only geometry
    // survives, scoped to that caller and the exact browser document.
    private struct Pair: Hashable { let source, target: String }
    private struct Frame {
        let document: UUID
        let url: URL?
        let size: CGSize
        let width, height: Int
        let until: ContinuousClock.Instant
    }
    private var frames: [Pair: Frame] = [:]

    func reset() {
        generation = UUID()
        frames.removeAll()
        clearActivity?.cancel()
        activity = nil
    }

    private func announce(_ message: String) {
        activity = message
        clearActivity?.cancel()
        clearActivity = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.activity = nil }
        }
    }

    struct Failure: Error { let reason: String }

    private func resolve(_ request: AgentPanelRequest, in workspace: Workspace) throws -> (Node, NSView) {
        let access = workspace.settings.agentPanelAccess ?? .control
        guard access != .off, request.operation == "screenshot" || access == .control else {
            throw Failure(reason: "Panel access is restricted in YAM Settings → Agents.")
        }
        guard Date().timeIntervalSince1970 < request.expires else {
            throw Failure(reason: "Request expired. Check the panel before retrying.")
        }
        guard let space = workspace.state?.spaces.first(where: { space in
            space.tabs.contains { $0.root.leaves.contains { $0.id == request.source && $0.isTerminal } }
        }), let node = space.tabs.lazy.flatMap({ $0.root.leaves }).first(where: { $0.id == request.target }),
              workspace.settings.allowed(node) else {
            throw Failure(reason: "Choose an open panel in your own space.")
        }
        guard let view = workspace.views[node.id], node.type != "selector" else {
            throw Failure(reason: "This panel has no rendered content yet. Open its tab on the Mac first.")
        }
        if view is EmbeddedWindow, workspace.state?.tab.root.leaves.contains(where: { $0.id == node.id }) != true {
            throw Failure(reason: "Open the native window's tab on the Mac before capturing it.")
        }
        return (node, view)
    }

    func respond(to request: AgentPanelRequest, in workspace: Workspace) async {
        let result: [String: Any]
        do {
            result = try await perform(request, in: workspace)
        } catch let failure as Failure {
            result = ["error": failure.reason]
        } catch {
            result = ["error": "The page changed or could not receive input. Take a new screenshot."]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: result, options: .withoutEscapingSlashes) else { return }
        workspace.send(["_panelReply", request.token, String(decoding: data, as: UTF8.self)])
    }

    private func perform(_ request: AgentPanelRequest, in workspace: Workspace) async throws -> [String: Any] {
        let (node, view) = try resolve(request, in: workspace)
        let pair = Pair(source: request.source, target: node.id)
        let epoch = generation
        guard busy.insert(node.id).inserted else { throw Failure(reason: "Panel busy. Try again shortly.") }
        defer { busy.remove(node.id) }
        frames = frames.filter { $0.value.until > .now }
        let browser = view as? BrowserView
        let changed = Failure(reason: "Take a new screenshot of this panel before controlling it.")
        if request.operation == "screenshot" {
            let size = browser?.web.bounds.size
            let document = browser?.documentID
            let url = browser?.web.url
            frames[pair] = nil
            announce("Agent viewing \(node.display)")
            guard let jpeg = await capture(view, node: node),
                  let source = CGImageSourceCreateWithData(jpeg as CFData, nil),
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int,
                  let height = info[kCGImagePropertyPixelHeight] as? Int else {
                throw Failure(reason: "No frame available. Bring the panel into view on the Mac and retry.")
            }
            guard try resolve(request, in: workspace).1 === view, epoch == generation,
                  document == browser?.documentID, size == browser?.web.bounds.size, url == browser?.web.url else {
                throw changed
            }
            var message = "View only."
            if let document, let size, let browser, let scheme = url?.scheme, ["https", "http"].contains(scheme),
               workspace.settings.agentPanelAccess != .view, !browser.web.isLoading {
                frames[pair] = Frame(document: document, url: url, size: size, width: width, height: height,
                                     until: .now.advanced(by: .seconds(90)))
                message = "Browser control available. Use image pixels from the top left."
            }
            return ["image": jpeg.base64EncodedString(), "width": width, "height": height, "message": message]
        }
        guard request.operation == "control", let browser else {
            throw Failure(reason: "Control is available for built-in WebKit pages only.")
        }
        guard let frame = frames[pair], frame.document == browser.documentID,
              frame.size == browser.web.bounds.size, frame.url == browser.web.url, !browser.web.isLoading else {
            throw changed
        }
        announce("Agent controlling \(node.display)")
        let message = try await browser.performPanelAction(request.args, width: frame.width, height: frame.height,
                                                           expires: request.expires)
        if request.args.first == "scroll" { frames = frames.filter { $0.key.target != node.id } }
        return ["message": message]
    }

    private func capture(_ view: NSView, node: Node) async -> Data? {
        if let app = view as? EmbeddedWindow {
            guard let frame = await app.screenshotFrame() else { return nil }
            return await MobilePreview.encode(frame)
        }
        if node.type == "editor" || node.type == "review" {
            let pixels = view.convertToBacking(view.bounds).size
            guard view.window != nil, !view.bounds.isEmpty, pixels.width * pixels.height <= 24_000_000,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let image = rep.cgImage else { return nil }
            return await MobilePreview.encode(CIImage(cgImage: image), terminal: true)
        }
        return await MobilePreview.jpeg(from: view)
    }
}
