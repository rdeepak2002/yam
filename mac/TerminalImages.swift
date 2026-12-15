import AppKit
import CryptoKit
import UniformTypeIdentifiers

/// Capture pasteboard-owned bytes during the AppKit event. Read files,
/// convert images and wait for the local or SSH helper off the main thread.
enum TerminalImages {
    enum Source: Sendable {
        case file(URL)
        case document(Data, String)
        case bytes(Data)
    }
    enum Issue: String, LocalizedError {
        case format = "Choose a regular file or copy a screenshot."
        case size = "Send up to 16 files and 32 MB at a time."
        case transfer = "Couldn’t deliver the file. Check the terminal connection and available disk space, then retry."
        var errorDescription: String? { rawValue }
    }

    static let maxBytes = 32 * 1024 * 1024
    static let formats = [UTType.png, .jpeg, .gif, .webP, .heic, .tiff].map { NSPasteboard.PasteboardType($0.identifier) }
    @MainActor static var dragTypes: [NSPasteboard.PasteboardType] {
        [.fileURL, .string] + formats + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    }

    // Only the image payload from this gesture. Never treat a URL or a
    // promised filename from a web page as permission to read a local file.
    @MainActor static func chromeImage(_ board: NSPasteboard, since initial: Int) -> Data? {
        let count = board.changeCount
        guard count != initial, let items = board.pasteboardItems, items.count == 1,
              let item = items.first, item.types.contains(.init("org.chromium.chromium-initiated-drag")),
              let type = item.availableType(from: formats), let data = item.data(forType: type),
              !data.isEmpty, data.count <= maxBytes, count == board.changeCount else { return nil }
        return data
    }

    @MainActor static func sources(_ board: NSPasteboard) throws -> [Source] {
        var result: [Source] = []
        var remaining = maxBytes
        for item in board.pasteboardItems ?? [] {
            guard result.count < 16 else { throw Issue.size }
            if let path = item.string(forType: .fileURL), let url = URL(string: path), url.isFileURL {
                result.append(.file(url))
            } else if let type = item.availableType(from: formats), let data = item.data(forType: type) {
                remaining -= data.count
                guard remaining >= 0 else { throw Issue.size }
                result.append(.bytes(data))
            }
        }
        return result
    }

    struct Header: Encodable {
        let ext: String
        let size: Int
        let sha256: String
    }

    static func prepare(_ source: Source, limit: Int) throws -> (Header, Data) {
        var bytes: Data
        switch source {
        case .document(let data, let ext):
            guard !data.isEmpty, data.count <= limit, (1...12).contains(ext.utf8.count),
                  ext.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) })
            else { throw Issue.format }
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            return (Header(ext: ext, size: data.count, sha256: digest), data)
        case .bytes(let data): bytes = data
        case .file(let url):
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let attrs = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true else { throw Issue.format }
            guard let size = attrs.fileSize, size <= limit else { throw Issue.size }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            bytes = try file.read(upToCount: limit + 1) ?? Data()
            guard bytes.count <= limit else { throw Issue.size }
            let ext = url.pathExtension.lowercased()
            if UTType(filenameExtension: ext)?.conforms(to: .image) != true {
                let suffix = ext.isEmpty ? "bin" : ext
                return try prepare(.document(bytes, suffix), limit: limit)
            }
        }
        guard bytes.count <= limit else { throw Issue.size }
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
              type.conforms(to: .image), CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, height <= 48_000_000 / width else { throw Issue.format }
        let suffix: String
        switch type {
        case .png: suffix = "png"
        case .jpeg: suffix = "jpg"
        case .webP: suffix = "webp"
        case .gif: suffix = "gif"
        default:
            // Screenshots pasted from Preview often arrive as TIFF. Apply
            // camera orientation when converting other image types to PNG.
            let data = NSMutableData()
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                           kCGImageSourceCreateThumbnailWithTransform: true,
                                           kCGImageSourceThumbnailMaxPixelSize: max(width, height)]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  let target = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
            else { throw Issue.format }
            CGImageDestinationAddImage(target, image, nil)
            guard CGImageDestinationFinalize(target) else { throw Issue.format }
            guard data.length <= limit else { throw Issue.size }
            bytes = data as Data
            suffix = "png"
        }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        return (Header(ext: suffix, size: bytes.count, sha256: digest), bytes)
    }

    static func deliver(_ images: [Source], executable: URL, pane: String, host: String) throws -> String {
        guard (1...16).contains(images.count) else { throw Issue.size }
        var remaining = maxBytes
        let payload = try images.map { item in
            let value = try autoreleasepool { try prepare(item, limit: remaining) }
            remaining -= value.1.count
            return value
        }
        let helper = Process(), input = Pipe(), output = Pipe()
        helper.executableURL = executable
        helper.arguments = ["paste-images", pane, host]
        helper.standardInput = input
        helper.standardOutput = output
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        let timeout = DispatchWorkItem { if helper.isRunning { helper.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: timeout)
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        defer {
            timeout.cancel()
            try? writer.close()
            try? reader.close()
            if helper.isRunning { helper.terminate() }
        }
        try writer.write(contentsOf: JSONEncoder().encode(payload.map(\.0)) + Data([10]))
        for (_, bytes) in payload { try writer.write(contentsOf: bytes) }
        try writer.close()
        var data = Data()
        while let chunk = try reader.read(upToCount: 4096), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= 65536 else { throw Issue.transfer }
        }
        helper.waitUntilExit()
        guard helper.terminationStatus == 0, let line = data.split(separator: 10).last,
              let paths = try? JSONDecoder().decode([String].self, from: line),
              paths.count == images.count else { throw Issue.transfer }
        return try paths.enumerated().map { i, path in
            guard path.hasPrefix("/"), path.contains("/.yam-session-\(pane)/paste-"),
                  path.hasSuffix("/\(i + 1).\(payload[i].0.ext)"),
                  path.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.transfer }
            if path.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,47,95].contains($0) }) {
                return path
            }
            return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
    }
}
