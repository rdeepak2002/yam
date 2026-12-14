import Foundation
import CryptoKit

/// Check the same decoder that populates the local cache, including a valid
/// signature from a different publisher and an authentic wrong repository.
@main struct Verify {
    static func main() async throws {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let trusted = ThemePublisher.whisker
        let original = try ThemePackage(bytes, pinned: trusted)
        var envelope = try JSONDecoder().decode([String: Data].self, from: bytes)
        let signer = Curve25519.Signing.PrivateKey()
        let other = ThemePublisher(repository: trusted.repository, publicKey: signer.publicKey.rawRepresentation)
        func rejected(_ body: Data, _ publisher: ThemePublisher) {
            precondition((try? ThemePackage(body, pinned: publisher)) == nil)
        }
        envelope["payload"]!.append(32)
        rejected(try JSONEncoder().encode(envelope), trusted)
        envelope["signature"] = try signer.signature(for: envelope["payload"]!)
        envelope["publicKey"] = other.publicKey
        let fork = try JSONEncoder().encode(envelope)
        rejected(fork, trusted)
        rejected(fork, ThemePublisher(repository: "someone/else", publicKey: other.publicKey))
        let valid = try ThemePackage(fork, pinned: other)
        precondition(valid.release == original.release)
        rejected(Data(repeating: 0, count: ThemePackage.limit + 1), trusted)
        if CommandLine.arguments.contains("--online") {
            let check = try await trusted.latest(after: 0)
            precondition(check?.bytes == bytes)
            let repeatCheck = try await trusted.latest(after: original.release)
            precondition(repeatCheck == nil)
        }
        print("Verified Whisker Quest release \(original.release)")
    }
}
