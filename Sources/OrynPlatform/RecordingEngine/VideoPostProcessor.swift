import AVFoundation
import CoreGraphics
import Foundation
#if canImport(OrynDomain)
import OrynDomain
#endif

public struct FinalizedMediaInspection: Sendable, Equatable {
    public var durationSeconds: Double
    public var width: Int
    public var height: Int
    public var frameRate: Int
    public var fileSizeBytes: Int64
}

public struct RecordingAIFrame: Sendable, Encodable {
    public let timestampMs: Int64
    public let jpeg: Data
}

/// Native AVFoundation media inspection, bounded thumbnail generation, fast-start web optimization, and lossless trimming.
public final class VideoPostProcessor: Sendable {
    public init() {}

    public func inspectVideo(at fileURL: URL) async throws -> FinalizedMediaInspection {
        let asset = AVURLAsset(url: fileURL)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)

        var width = 1920
        var height = 1080
        var fps = 30

        if let track = videoTracks.first {
            let naturalSize = try await track.load(.naturalSize)
            let transform = try await track.load(.preferredTransform)
            let transformed = naturalSize.applying(transform)
            width = max(2, Int(abs(transformed.width).rounded()))
            height = max(2, Int(abs(transformed.height).rounded()))
            let nominalFPS = try await track.load(.nominalFrameRate)
            if nominalFPS > 0 {
                fps = Int(nominalFPS.rounded())
            }
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        return FinalizedMediaInspection(
            durationSeconds: max(0.0, CMTimeGetSeconds(duration)),
            width: width,
            height: height,
            frameRate: fps,
            fileSizeBytes: sizeBytes
        )
    }

    /// Generates a bounded thumbnail (`640×360` max) without loading full-resolution frames repeatedly.
    public func generateThumbnail(for videoURL: URL, destinationURL: URL) async throws {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration)
        let previewSeconds = min(max(0.2, CMTimeGetSeconds(duration) * 0.15), 2.0)
        let targetTime = CMTime(seconds: previewSeconds.isFinite ? previewSeconds : 0.0, preferredTimescale: 600)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)

        let (cgImage, _) = try await generator.image(at: targetTime)
        let bitmapRep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpegData = bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.82]) else {
            throw OrynError.recordingFinalizationFailed(reason: "Could not encode JPEG thumbnail.")
        }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try jpegData.write(to: destinationURL, options: .atomic)
    }

    public func sampleFramesForAI(from videoURL: URL) async throws -> [RecordingAIFrame] {
        let asset = AVURLAsset(url: videoURL)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else {
            throw OrynError.validationFailed(field: "Recording", reason: "The video has no readable duration.")
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let tolerance = CMTime(value: 100, timescale: 1000)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let count = Int(min(24, ceil(duration / 2) + 1))
        let edge = min(0.1, duration / 4)
        var frames: [RecordingAIFrame] = []
        for index in 0..<count {
            try Task.checkCancellation()
            let seconds = edge + (duration - 2 * edge) * Double(index) / Double(count - 1)
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            for size in [1024, 720, 480] {
                generator.maximumSize = CGSize(width: size, height: size)
                guard let (image, actualTime) = try? await generator.image(at: time),
                      actualTime.seconds.isFinite else { continue }
                let bitmap = NSBitmapImageRep(cgImage: image)
                let jpeg = [0.68, 0.44, 0.25].lazy.compactMap {
                    bitmap.representation(using: .jpeg, properties: [.compressionFactor: $0])
                }.first { $0.count <= 24 * 1024 }
                guard let jpeg else { continue }
                let timestamp = Int64(max(0, actualTime.seconds * 1000).rounded())
                if frames.last?.timestampMs != timestamp {
                    frames.append(RecordingAIFrame(timestampMs: timestamp, jpeg: jpeg))
                }
                break
            }
        }
        guard !frames.isEmpty else {
            throw OrynError.validationFailed(field: "Recording", reason: "Could not extract screenshots from this video.")
        }
        return frames
    }

    /// Trims a local MP4 recording to `[startSeconds, endSeconds]` using native `AVAssetExportSession`
    /// with `shouldOptimizeForNetworkUse = true` (fast-start `moov` atom at file front for progressive playback).
    public func trimVideo(
        sourceURL: URL,
        startSeconds: Double,
        endSeconds: Double,
        destinationURL: URL
    ) async throws -> FinalizedMediaInspection {
        guard endSeconds > startSeconds + 0.1 else {
            throw OrynError.trimFailed(reason: "Trim end time must be at least 0.1s after start time.")
        }
        let asset = AVURLAsset(url: sourceURL)
        let preset = AVAssetExportPresetPassthrough
        guard let exportSession = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw OrynError.trimFailed(reason: "Could not create native AVAssetExportSession.")
        }

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            try FileManager.default.removeItem(at: destinationURL)
        }
        try FileManager.default.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        let start = CMTime(seconds: max(0, startSeconds), preferredTimescale: 600)
        let end = CMTime(seconds: endSeconds, preferredTimescale: 600)
        exportSession.timeRange = CMTimeRange(start: start, end: end)
        exportSession.shouldOptimizeForNetworkUse = true

        try await exportSession.export(to: destinationURL, as: .mp4)
        return try await inspectVideo(at: destinationURL)
    }
}

import AppKit
