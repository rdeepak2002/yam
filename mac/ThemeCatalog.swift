import Foundation
import CryptoKit

/// Importing a signed package pins both repository and publisher. Updates
/// cannot change either, including when GitHub is serving an older branch.
struct ThemePublisher: Codable, Equatable {
    let repository: String
    let publicKey: Data

    static let whisker = ThemePublisher(repository: "rdeepak2002/yam-whisker-quest",
        publicKey: Data(base64Encoded: "nwOjE2tqAR0YI2xePJAFuPpN3M3Rupn+JSjkxrzfL5k=")!)

    var cacheName: String { ThemePackage.digest(Data(repository.utf8) + publicKey) + ".yam" }

    struct DownloadError: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func parse(_ link: String) throws -> String {
        var name = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "https://github.com/"
        if name.hasPrefix(prefix) { name.removeFirst(prefix.count) }
        if name.hasSuffix("/") { name.removeLast() }
        if name.hasSuffix(".git") { name.removeLast(4) }
        guard name.range(of: #"\A[A-Za-z0-9_-]{1,39}/[A-Za-z0-9_-][A-Za-z0-9_.-]{0,99}\z"#,
                         options: .regularExpression) != nil else {
            throw DownloadError(reason: "Enter a public GitHub repository such as https://github.com/owner/theme.")
        }
        return name
    }

    static func download(_ link: String, pinned: ThemePublisher? = nil, tag: String? = nil) async throws -> ThemePackage? {
        let name = try parse(link)
        guard let url = URL(string: "https://raw.githubusercontent.com/\(name)/main/theme.yam") else {
            throw ThemePackage.Invalid()
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        if let tag { request.setValue(tag, forHTTPHeaderField: "If-None-Match") }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        switch http.statusCode {
        case 304 where tag != nil: return nil
        case 200: break
        case 403, 404:
            throw DownloadError(reason: "No public theme.yam found on main. Check the link and repository visibility.")
        default: throw DownloadError(reason: "GitHub returned HTTP \(http.statusCode). Try again later.")
        }
        guard http.expectedContentLength <= ThemePackage.limit else { throw ThemePackage.Invalid() }
        var body = Data()
        for try await byte in stream {
            guard body.count < ThemePackage.limit else { throw ThemePackage.Invalid() }
            body.append(byte)
        }
        var package = try ThemePackage(body, pinned: pinned)
        guard package.publisher.repository.caseInsensitiveCompare(name) == .orderedSame else {
            throw ThemePackage.Invalid()
        }
        package.tag = http.value(forHTTPHeaderField: "ETag")
        return package
    }

    func latest(after release: Int, tag: String? = nil) async throws -> ThemePackage? {
        guard let update = try await Self.download(repository, pinned: self, tag: tag) else { return nil }
        return update.release > release ? update : nil
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}

struct ThemePackage {
    static let limit = 6 * 1024 * 1024
    let publisher: ThemePublisher
    let release: Int
    let bytes, payload: Data
    var tag: String?

    struct Invalid: LocalizedError {
        var errorDescription: String? { "Check the theme’s size, format, publisher and signature." }
    }
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    init(_ body: Data, pinned: ThemePublisher? = nil) throws {
        struct Envelope: Decodable { let publicKey, signature, payload: Data }
        struct Manifest: Decodable { let repository: String; let schema, release: Int }
        let decoder = JSONDecoder()
        guard body.count <= Self.limit,
              let file = try? decoder.decode(Envelope.self, from: body),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: file.publicKey),
              key.isValidSignature(file.signature, for: file.payload),
              let info = try? decoder.decode(Manifest.self, from: file.payload),
              info.schema == 1, info.release > 0,
              (try? ThemePublisher.parse(info.repository)) == info.repository
        else { throw Invalid() }
        publisher = ThemePublisher(repository: info.repository, publicKey: file.publicKey)
        guard pinned == nil || publisher == pinned else { throw Invalid() }
        bytes = body
        payload = file.payload
        release = info.release
    }

    static func read(_ url: URL) throws -> Data {
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let bytes = info.fileSize, bytes <= limit else { throw Invalid() }
        return try Data(contentsOf: url)
    }
}
