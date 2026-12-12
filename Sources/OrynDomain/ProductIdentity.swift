import Foundation

/// Central configurable product identity so branding, storage folder naming,
/// URL scheme, and quota safeguards remain decoupled from business logic.
public struct ProductIdentity: Sendable, Codable, Equatable {
    public var productName: String
    public var tagline: String
    public var bundleIdentifier: String
    public var urlScheme: String
    public var dedicatedCloudFolderName: String
    public var defaultAPIBaseURL: URL
    public var defaultShareBaseURL: URL
    /// Soft daily upload ceiling per user (700 GiB) below Google Drive's 750 GiB/day hard cap.
    public var dailyUploadSoftLimitBytes: Int64
    /// Maximum allowed metadata request payload size (64 KiB) to guarantee no media bytes traverse the API.
    public var maxMetadataPayloadBytes: Int
    /// Minimum required free local disk space before starting a recording (512 MiB).
    public var minimumFreeDiskBytes: Int64
    /// Raw 32-byte Ed25519 public key (Base64) used to verify signed OTA app updates.
    public var releaseSigningPublicKeyBase64: String

    public var downloadPortalURL: URL {
        defaultShareBaseURL.appendingPathComponent("download")
    }

    public init(
        productName: String = "Oryn",
        tagline: String = "Your recordings. Your storage. Your rules.",
        bundleIdentifier: String = "com.oryn.recorder",
        urlScheme: String = "oryn",
        dedicatedCloudFolderName: String = "Oryn Recordings",
        defaultAPIBaseURL: URL = URL(string: "https://oryn-sharing.ziyadhamdym.workers.dev")!,
        defaultShareBaseURL: URL = URL(string: "https://oryn-sharing.ziyadhamdym.workers.dev")!,
        dailyUploadSoftLimitBytes: Int64 = 700 * 1024 * 1024 * 1024,
        maxMetadataPayloadBytes: Int = 64 * 1024,
        minimumFreeDiskBytes: Int64 = 512 * 1024 * 1024,
        releaseSigningPublicKeyBase64: String = "ECSSLpEoN3SA2k11fIemfozmppr2zPX4g+LOZH7hlyg="
    ) {
        self.productName = productName
        self.tagline = tagline
        self.bundleIdentifier = bundleIdentifier
        self.urlScheme = urlScheme
        self.dedicatedCloudFolderName = dedicatedCloudFolderName
        self.defaultAPIBaseURL = defaultAPIBaseURL
        self.defaultShareBaseURL = defaultShareBaseURL
        self.dailyUploadSoftLimitBytes = dailyUploadSoftLimitBytes
        self.maxMetadataPayloadBytes = maxMetadataPayloadBytes
        self.minimumFreeDiskBytes = minimumFreeDiskBytes
        self.releaseSigningPublicKeyBase64 = releaseSigningPublicKeyBase64
    }

    public static let `default` = ProductIdentity()
}
