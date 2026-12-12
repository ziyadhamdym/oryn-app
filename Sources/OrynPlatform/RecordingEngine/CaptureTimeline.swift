import CoreMedia
import COrynRecordingCore

/// Adapts Core Media times for the Rust clock. The recorder serializes all access.
final class CaptureTimeline {
    enum Track {
        case video
        case systemAudio
        case microphone

        var nativeValue: OrynCaptureTrack {
            switch self {
            case .video: return OrynCaptureTrack(ORYN_CAPTURE_VIDEO)
            case .systemAudio: return OrynCaptureTrack(ORYN_CAPTURE_SYSTEM_AUDIO)
            case .microphone: return OrynCaptureTrack(ORYN_CAPTURE_MICROPHONE)
            }
        }
    }

    private static let timeScale: CMTimeScale = 1_000_000_000
    private let handle: OpaquePointer

    init?() {
        guard let handle = oryn_capture_clock_create() else { return nil }
        self.handle = handle
    }

    deinit {
        oryn_capture_clock_destroy(handle)
    }

    @discardableResult
    func pause(at hostTime: CMTime) -> Bool {
        guard let ticks = Self.ticks(for: hostTime) else { return false }
        return oryn_capture_clock_pause(handle, ticks)
    }

    @discardableResult
    func resume(at hostTime: CMTime) -> Bool {
        guard let ticks = Self.ticks(for: hostTime) else { return false }
        return oryn_capture_clock_resume(handle, ticks)
    }

    func map(_ hostTime: CMTime, track: Track) -> CMTime? {
        guard let ticks = Self.ticks(for: hostTime) else { return nil }
        let mapped = oryn_capture_clock_map(handle, track.nativeValue, ticks)
        guard mapped >= 0 else { return nil }

        // Preserve the original rational timestamp when there is no pause offset.
        return mapped == ticks ? hostTime : CMTime(value: mapped, timescale: Self.timeScale)
    }

    private static func ticks(for time: CMTime) -> Int64? {
        guard time.isNumeric, time.epoch == 0 else { return nil }
        let scaled = CMTimeConvertScale(time, timescale: timeScale, method: .roundHalfAwayFromZero)
        guard scaled.isNumeric, scaled.value >= 0 else { return nil }
        return scaled.value
    }
}
