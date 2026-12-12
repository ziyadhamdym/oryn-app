import CryptoKit
import Foundation
import os
#if canImport(OrynDomain)
import OrynDomain
#endif

public protocol CredentialStoreProtocol: Sendable {
    func saveSecret(_ data: Data, forKey key: String) throws
    func loadSecret(forKey key: String) throws -> Data?
    func deleteSecret(forKey key: String) throws
}

extension CredentialStoreProtocol {
    public func saveCodable<T: Encodable>(_ value: T, forKey key: String) throws {
        let data = try JSONEncoder().encode(value)
        try saveSecret(data, forKey: key)
    }

    public func loadCodable<T: Decodable>(_ type: T.Type, forKey key: String) throws -> T? {
        guard let data = try loadSecret(forKey: key) else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

/// Native AES-256-GCM (`CryptoKit`) encrypted credential vault stored in the user's protected
/// `Application Support/Oryn/Vault` directory (`0700` dir / `0600` owner-only files).
///
/// Avoids legacy macOS Login Keychain (`SecItem*`) code-signature ACL prompts that scare users
/// with system password dialogs on install or across OTA app updates, while keeping OAuth tokens
/// and owner secrets authenticated and encrypted at rest.
public final class KeychainCredentialStore: CredentialStoreProtocol, @unchecked Sendable {
    private let vaultFileURL: URL
    private let keyFileURL: URL
    private let ioLock = OSAllocatedUnfairLock()

    public init(
        serviceName: String = "\(ProductIdentity.default.bundleIdentifier).credentials",
        directoryURL: URL? = nil
    ) {
        let baseDir: URL
        if let directoryURL {
            baseDir = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport
                .appendingPathComponent(ProductIdentity.default.productName, isDirectory: true)
                .appendingPathComponent("Vault", isDirectory: true)
        }

        let safeName = serviceName
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "..", with: "_")
        self.vaultFileURL = baseDir.appendingPathComponent("\(safeName).enc")
        self.keyFileURL = baseDir.appendingPathComponent(".master.key")
    }

    public func saveSecret(_ data: Data, forKey key: String) throws {
        try ioLock.withLock {
            var entries = try readDecryptedDictionaryUnlocked()
            entries[key] = data
            try writeEncryptedDictionaryUnlocked(entries)
        }
    }

    public func loadSecret(forKey key: String) throws -> Data? {
        try ioLock.withLock {
            let entries = try readDecryptedDictionaryUnlocked()
            return entries[key]
        }
    }

    public func deleteSecret(forKey key: String) throws {
        try ioLock.withLock {
            var entries = try readDecryptedDictionaryUnlocked()
            if entries.removeValue(forKey: key) != nil {
                try writeEncryptedDictionaryUnlocked(entries)
            }
        }
    }

    // MARK: - Private AES-256-GCM Persistence

    private func ensureVaultDirectoryUnlocked() throws {
        let fm = FileManager.default
        let dir = vaultFileURL.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
    }

    private func loadOrCreateSymmetricKeyUnlocked() throws -> SymmetricKey {
        try ensureVaultDirectoryUnlocked()
        let fm = FileManager.default
        if fm.fileExists(atPath: keyFileURL.path),
           let rawKey = try? Data(contentsOf: keyFileURL),
           rawKey.count == 32 {
            return SymmetricKey(data: rawKey)
        }

        let generated = SymmetricKey(size: .bits256)
        let rawBytes = generated.withUnsafeBytes { Data($0) }
        try writeProtectedFileUnlocked(rawBytes, to: keyFileURL)
        return generated
    }

    private func readDecryptedDictionaryUnlocked() throws -> [String: Data] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: vaultFileURL.path) else {
            return [:]
        }
        guard let combined = try? Data(contentsOf: vaultFileURL), !combined.isEmpty else {
            return [:]
        }
        let key = try loadOrCreateSymmetricKeyUnlocked()
        do {
            let sealedBox = try AES.GCM.SealedBox(combined: combined)
            let plaintext = try AES.GCM.open(sealedBox, using: key)
            return try JSONDecoder().decode([String: Data].self, from: plaintext)
        } catch {
            // If vault key rotated or file was corrupted, reset cleanly rather than crashing launch
            try? fm.removeItem(at: vaultFileURL)
            return [:]
        }
    }

    private func writeEncryptedDictionaryUnlocked(_ dictionary: [String: Data]) throws {
        let key = try loadOrCreateSymmetricKeyUnlocked()
        let plaintext = try JSONEncoder().encode(dictionary)
        let sealedBox = try AES.GCM.seal(plaintext, using: key)
        guard let combined = sealedBox.combined else {
            throw OrynError.keychainFailure(status: -1)
        }
        try writeProtectedFileUnlocked(combined, to: vaultFileURL)
    }

    private func writeProtectedFileUnlocked(_ data: Data, to destinationURL: URL) throws {
        try ensureVaultDirectoryUnlocked()
        let fm = FileManager.default
        let tempURL = destinationURL
            .deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: tempURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
        if fm.fileExists(atPath: destinationURL.path) {
            _ = try fm.replaceItemAt(destinationURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destinationURL)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationURL.path)
    }
}

/// Deterministic in-memory credential store for automated unit & integration tests.
public final class InMemoryCredentialStore: CredentialStoreProtocol, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[String: Data]>(initialState: [:])

    public init() {}

    public func saveSecret(_ data: Data, forKey key: String) throws {
        lock.withLock { $0[key] = data }
    }

    public func loadSecret(forKey key: String) throws -> Data? {
        lock.withLock { $0[key] }
    }

    public func deleteSecret(forKey key: String) throws {
        _ = lock.withLock { $0.removeValue(forKey: key) }
    }
}
