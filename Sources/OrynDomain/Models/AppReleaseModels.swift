import Foundation

/// Signed release metadata served by `/v1/releases/latest` for automatic OTA macOS updates.
public struct AppReleaseManifest: Sendable, Codable, Equatable {
    public var version: String
    public var buildNumber: Int
    public var publishedAt: String
    public var releaseNotes: String
    public var dmgURL: String
    public var zipURL: String
    public var sha256: String
    public var ed25519Signature: String
    public var fileSizeBytes: Int64
    public var minimumSystemVersion: String

    public init(
        version: String,
        buildNumber: Int,
        publishedAt: String,
        releaseNotes: String,
        dmgURL: String,
        zipURL: String,
        sha256: String,
        ed25519Signature: String,
        fileSizeBytes: Int64,
        minimumSystemVersion: String = "26.0"
    ) {
        self.version = version
        self.buildNumber = buildNumber
        self.publishedAt = publishedAt
        self.releaseNotes = releaseNotes
        self.dmgURL = dmgURL
        self.zipURL = zipURL
        self.sha256 = sha256
        self.ed25519Signature = ed25519Signature
        self.fileSizeBytes = fileSizeBytes
        self.minimumSystemVersion = minimumSystemVersion
    }

    /// Canonical message signed by the Ed25519 release private key.
    public var canonicalSignedPayload: String {
        "\(version)|\(buildNumber)|\(sha256.lowercased())"
    }

    /// Returns true if this manifest represents a newer release than the running app.
    public func isNewer(thanVersion currentVersion: String, buildNumber currentBuild: Int) -> Bool {
        let cmp = Self.compareSemanticVersions(version, currentVersion)
        if cmp != 0 {
            return cmp > 0
        }
        return buildNumber > currentBuild
    }

    public static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> Int {
        let leftParts = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let rightParts = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(leftParts.count, rightParts.count)
        for index in 0..<count {
            let l = index < leftParts.count ? leftParts[index] : 0
            let r = index < rightParts.count ? rightParts[index] : 0
            if l != r {
                return l > r ? 1 : -1
            }
        }
        return 0
    }
}

public enum AppUpdateStatus: Sendable, Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String, currentBuild: Int)
    case updateAvailable(AppReleaseManifest)
    case downloading(manifest: AppReleaseManifest, progress: Double)
    case installing(manifest: AppReleaseManifest)
    case failed(message: String)

    public var availableManifest: AppReleaseManifest? {
        switch self {
        case .updateAvailable(let manifest),
             .downloading(let manifest, _),
             .installing(let manifest):
            return manifest
        default:
            return nil
        }
    }
}
