import AppKit
import CryptoKit
import Foundation
#if canImport(OrynDomain)
import OrynDomain
#endif

public enum AppUpdateError: LocalizedError, Sendable {
    case invalidManifestURL
    case untrustedSignature
    case invalidDownloadURL
    case checksumMismatch(expected: String, actual: String)
    case extractionFailed(String)
    case invalidExtractedAppBundle
    case notRunningFromAppBundle

    public var errorDescription: String? {
        switch self {
        case .invalidManifestURL:
            return "Invalid update feed URL."
        case .untrustedSignature:
            return "Update signature verification failed."
        case .invalidDownloadURL:
            return "Invalid update package download URL."
        case .checksumMismatch:
            return "Downloaded update package failed SHA-256 integrity verification."
        case .extractionFailed(let details):
            return "Could not unpack update archive: \(details)"
        case .invalidExtractedAppBundle:
            return "Downloaded update did not contain a valid signed Oryn.app bundle."
        case .notRunningFromAppBundle:
            return "Automatic self-update requires running Oryn.app."
        }
    }
}

/// Cryptographically verified (Ed25519 + SHA-256) OTA self-updater for macOS Direct Distribution.
public actor AppUpdateService {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public nonisolated static var currentVersionString: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
    }

    public nonisolated static var currentBuildNumber: Int {
        if let raw = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
           let parsed = Int(raw) {
            return parsed
        }
        return 1
    }

    /// Verifies that `manifest` carries a valid Ed25519 signature from Oryn's release signing key.
    public nonisolated static func verifyManifestSignature(
        _ manifest: AppReleaseManifest,
        publicKeyBase64: String
    ) -> Bool {
        guard let pubKeyData = Data(base64Encoded: publicKeyBase64),
              let sigData = Data(base64Encoded: manifest.ed25519Signature),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubKeyData) else {
            return false
        }
        let message = Data(manifest.canonicalSignedPayload.utf8)
        return publicKey.isValidSignature(sigData, for: message)
    }

    public func checkForUpdates(
        apiBaseURL: URL,
        fallbackBaseURL: URL = ProductIdentity.default.defaultAPIBaseURL,
        publicKeyBase64: String = ProductIdentity.default.releaseSigningPublicKeyBase64
    ) async throws -> AppReleaseManifest? {
        let candidateBases = [apiBaseURL, fallbackBaseURL]
        var lastError: Error?

        for base in candidateBases {
            guard let feedURL = URL(string: "/v1/releases/latest", relativeTo: base)?.absoluteURL else {
                continue
            }
            var request = URLRequest(url: feedURL)
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            request.timeoutInterval = 12

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { continue }
                if http.statusCode == 404 {
                    return nil
                }
                guard (200..<300).contains(http.statusCode) else {
                    continue
                }
                let manifest = try JSONDecoder().decode(AppReleaseManifest.self, from: data)
                guard Self.verifyManifestSignature(manifest, publicKeyBase64: publicKeyBase64) else {
                    throw AppUpdateError.untrustedSignature
                }
                if manifest.isNewer(
                    thanVersion: Self.currentVersionString,
                    buildNumber: Self.currentBuildNumber
                ) {
                    return manifest
                }
                return nil
            } catch let error as AppUpdateError {
                throw error
            } catch {
                lastError = error
            }
        }

        if let lastError {
            throw lastError
        }
        return nil
    }

    public func downloadAndInstall(
        manifest: AppReleaseManifest,
        publicKeyBase64: String = ProductIdentity.default.releaseSigningPublicKeyBase64,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws {
        guard Self.verifyManifestSignature(manifest, publicKeyBase64: publicKeyBase64) else {
            throw AppUpdateError.untrustedSignature
        }
        guard let zipURL = URL(string: manifest.zipURL),
              zipURL.scheme?.lowercased() == "https" || zipURL.host == "127.0.0.1" || zipURL.host == "localhost" else {
            throw AppUpdateError.invalidDownloadURL
        }

        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            throw AppUpdateError.notRunningFromAppBundle
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("oryn-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)

        let archivePath = stagingDir.appendingPathComponent("Oryn-update.zip")
        onProgress(0.05)

        var request = URLRequest(url: zipURL)
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.timeoutInterval = 180

        let (asyncBytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            try? fm.removeItem(at: stagingDir)
            throw AppUpdateError.invalidDownloadURL
        }

        let expectedLength = max(manifest.fileSizeBytes, response.expectedContentLength)
        fm.createFile(atPath: archivePath.path, contents: nil)
        let handle = try FileHandle(forWritingTo: archivePath)
        var hasher = SHA256()
        var receivedBytes: Int64 = 0
        var chunkBuffer = Data()
        chunkBuffer.reserveCapacity(65_536)

        for try await byte in asyncBytes {
            chunkBuffer.append(byte)
            if chunkBuffer.count >= 65_536 {
                try handle.write(contentsOf: chunkBuffer)
                hasher.update(data: chunkBuffer)
                receivedBytes += Int64(chunkBuffer.count)
                chunkBuffer.removeAll(keepingCapacity: true)
                if expectedLength > 0 {
                    let fraction = min(0.88, max(0.05, Double(receivedBytes) / Double(expectedLength) * 0.88))
                    onProgress(fraction)
                }
            }
        }
        if !chunkBuffer.isEmpty {
            try handle.write(contentsOf: chunkBuffer)
            hasher.update(data: chunkBuffer)
            receivedBytes += Int64(chunkBuffer.count)
            chunkBuffer.removeAll()
        }
        try handle.close()

        let digestHex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard digestHex.lowercased() == manifest.sha256.lowercased() else {
            try? fm.removeItem(at: stagingDir)
            throw AppUpdateError.checksumMismatch(expected: manifest.sha256, actual: digestHex)
        }
        onProgress(0.92)

        let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        try Self.runProcess("/usr/bin/ditto", arguments: ["-x", "-k", archivePath.path, unpackDir.path])
        let newAppURL = unpackDir.appendingPathComponent("Oryn.app", isDirectory: true)
        let executableURL = newAppURL.appendingPathComponent("Contents/MacOS/Oryn")
        guard fm.isExecutableFile(atPath: executableURL.path) else {
            try? fm.removeItem(at: stagingDir)
            throw AppUpdateError.invalidExtractedAppBundle
        }

        _ = try? Self.runProcess("/usr/bin/xattr", arguments: ["-cr", newAppURL.path])
        try Self.runProcess("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", newAppURL.path])
        onProgress(0.98)

        let destinationAppURL = Self.resolveWritableInstallURL(currentBundleURL: bundleURL)
        let helperScriptURL = stagingDir.appendingPathComponent("apply_update.sh")
        let currentPID = ProcessInfo.processInfo.processIdentifier

        let script = """
        #!/bin/bash
        set -e
        TARGET_PID=\(currentPID)
        SRC_APP=\(Self.shellSingleQuote(newAppURL.path))
        DEST_APP=\(Self.shellSingleQuote(destinationAppURL.path))
        STAGING_DIR=\(Self.shellSingleQuote(stagingDir.path))

        for _ in $(seq 1 60); do
            if ! kill -0 "$TARGET_PID" 2>/dev/null; then
                break
            fi
            sleep 0.25
        done

        mkdir -p "$(dirname "$DEST_APP")"
        rm -rf "$DEST_APP"
        /usr/bin/ditto "$SRC_APP" "$DEST_APP"
        /usr/bin/xattr -cr "$DEST_APP" 2>/dev/null || true
        /usr/bin/open "$DEST_APP"
        rm -rf "$STAGING_DIR"
        """

        try script.write(to: helperScriptURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helperScriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/bin/bash")
        launcher.arguments = [helperScriptURL.path]
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()

        onProgress(1.0)
        await MainActor.run {
            NSApplication.shared.terminate(nil)
        }
    }

    private nonisolated static func resolveWritableInstallURL(currentBundleURL: URL) -> URL {
        let fm = FileManager.default
        let path = currentBundleURL.path
        // If user launched Oryn directly from inside a mounted read-only DMG (/Volumes/...),
        // install cleanly into /Applications/Oryn.app (or ~/Applications/Oryn.app).
        if !path.hasPrefix("/Volumes/"),
           fm.isWritableFile(atPath: currentBundleURL.deletingLastPathComponent().path) {
            return currentBundleURL
        }
        if fm.isWritableFile(atPath: "/Applications") {
            return URL(fileURLWithPath: "/Applications/Oryn.app")
        }
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        try? fm.createDirectory(at: userApps, withIntermediateDirectories: true)
        return userApps.appendingPathComponent("Oryn.app")
    }

    @discardableResult
    private nonisolated static func runProcess(_ executable: String, arguments: [String]) throws -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        try proc.run()
        proc.waitUntilExit()
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard proc.terminationStatus == 0 else {
            throw AppUpdateError.extractionFailed(out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return out
    }

    private nonisolated static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
