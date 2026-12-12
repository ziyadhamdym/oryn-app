import CryptoKit
import Foundation
import Testing
@testable import OrynDomain
@testable import OrynPlatform

@Suite("OTA Release Verification & Version Comparison")
struct AppUpdateTests {
    @Test("Ed25519 manifest signature verification succeeds only for authentic signed releases")
    func verifyManifestSignature() throws {
        let privateKey = Curve25519.Signing.PrivateKey()
        let publicKeyBase64 = privateKey.publicKey.rawRepresentation.base64EncodedString()

        let sha = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let canonical = "1.2.0|5|\(sha)"
        let signature = try privateKey.signature(for: Data(canonical.utf8)).base64EncodedString()

        let validManifest = AppReleaseManifest(
            version: "1.2.0",
            buildNumber: 5,
            publishedAt: "2026-11-27T19:00:00Z",
            releaseNotes: "Faster exports and instant OTA updates.",
            dmgURL: "https://oryn-sharing.ziyadhamdym.workers.dev/download/mac",
            zipURL: "https://oryn-sharing.ziyadhamdym.workers.dev/releases/Oryn.zip",
            sha256: sha,
            ed25519Signature: signature,
            fileSizeBytes: 4_200_000
        )

        #expect(AppUpdateService.verifyManifestSignature(validManifest, publicKeyBase64: publicKeyBase64))
        #expect(validManifest.isNewer(thanVersion: "1.0.0", buildNumber: 1))
        #expect(validManifest.isNewer(thanVersion: "1.2.0", buildNumber: 4))
        #expect(!validManifest.isNewer(thanVersion: "1.2.0", buildNumber: 5))
        #expect(!validManifest.isNewer(thanVersion: "1.3.0", buildNumber: 1))

        var tampered = validManifest
        tampered.sha256 = String(repeating: "a", count: 64)
        #expect(!AppUpdateService.verifyManifestSignature(tampered, publicKeyBase64: publicKeyBase64))
    }

    @Test("Encrypted local credential vault persists, updates, and deletes secrets without macOS Keychain prompts")
    func encryptedCredentialVaultRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("oryn-vault-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = KeychainCredentialStore(serviceName: "test.credentials", directoryURL: tempDir)
        #expect(try store.loadSecret(forKey: "oauth") == nil)

        let secret1 = Data("refresh-token-alpha".utf8)
        try store.saveSecret(secret1, forKey: "oauth")
        #expect(try store.loadSecret(forKey: "oauth") == secret1)

        // Verify persisted ciphertext on disk does not contain plaintext token bytes
        let vaultFile = tempDir.appendingPathComponent("test.credentials.enc")
        let rawOnDisk = try Data(contentsOf: vaultFile)
        #expect(rawOnDisk.range(of: secret1) == nil)

        // Re-instantiate store to confirm reload from disk with same master key
        let reloadedStore = KeychainCredentialStore(serviceName: "test.credentials", directoryURL: tempDir)
        #expect(try reloadedStore.loadSecret(forKey: "oauth") == secret1)

        try reloadedStore.deleteSecret(forKey: "oauth")
        #expect(try reloadedStore.loadSecret(forKey: "oauth") == nil)
    }
}
