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

    func latest(after release: Int) async throws -> ThemePackage? {
        let url = URL(string: "https://raw.githubusercontent.com/\(repository)/main/theme.yam")!
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 30
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (stream, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= ThemePackage.limit else { throw URLError(.badServerResponse) }
        var body = Data()
        for try await byte in stream {
            guard body.count < ThemePackage.limit else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(byte)
        }
        let update = try ThemePackage(body, pinned: self)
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
              info.repository.range(of: #"\A[A-Za-z0-9_-]{1,39}/[A-Za-z0-9_-]{1,100}\z"#, options: .regularExpression) != nil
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
