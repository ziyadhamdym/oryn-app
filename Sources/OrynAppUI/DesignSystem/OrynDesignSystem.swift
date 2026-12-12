import AppKit
import AVFoundation
import SwiftUI
#if canImport(OrynDomain)
import OrynDomain
#endif
#if canImport(OrynPlatform)
import OrynPlatform
#endif

public enum OrynTokens {
    public static let spaceXS: CGFloat = 4
    public static let spaceSM: CGFloat = 8
    public static let spaceMD: CGFloat = 12
    public static let spaceLG: CGFloat = 16
    public static let spaceXL: CGFloat = 24
    public static let spaceXXL: CGFloat = 32

    public static let radiusSM: CGFloat = 8
    public static let radiusMD: CGFloat = 12
    public static let radiusLG: CGFloat = 16
    public static let radiusPill: CGFloat = 999

    public static let accent = Color(red: 0.16, green: 0.48, blue: 0.98)
    public static let recordingRed = Color(red: 0.94, green: 0.24, blue: 0.22)
    public static let successGreen = Color(red: 0.16, green: 0.72, blue: 0.42)
    public static let warningAmber = Color(red: 0.95, green: 0.64, blue: 0.15)
}

extension View {
    /// Applies macOS 26/27 Liquid Glass cleanly on floating controls and pills while respecting Reduced Transparency.
    @ViewBuilder
    public func orynFloatingSurface(cornerRadius: CGFloat = OrynTokens.radiusLG) -> some View {
        self
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    public func orynCard() -> some View {
        self
            .padding(OrynTokens.spaceLG)
            .background(
                RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

public struct StatusBadgeView: View {
    public let label: String
    public let systemImage: String
    public let tint: Color

    public init(label: String, systemImage: String, tint: Color) {
        self.label = label
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        Label(label, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
            .accessibilityLabel(label)
    }
}

public struct LiveAudioMeterView: View {
    public let level: Float
    public let isMuted: Bool

    public init(level: Float, isMuted: Bool) {
        self.level = level
        self.isMuted = isMuted
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                if !isMuted {
                    Capsule()
                        .fill(level > 0.85 ? OrynTokens.recordingRed : OrynTokens.successGreen)
                        .frame(width: max(4, geo.size.width * CGFloat(min(max(level, 0), 1))))
                        .animation(.linear(duration: 0.08), value: level)
                }
            }
        }
        .frame(height: 6)
        .accessibilityLabel(isMuted ? "Microphone muted" : "Microphone input level \(Int(level * 100)) percent")
    }
}

public struct ErrorRecoveryBannerView: View {
    public let error: OrynError
    public let onRecover: (RecoveryAction) -> Void
    public let onDismiss: () -> Void

    public init(
        error: OrynError,
        onRecover: @escaping (RecoveryAction) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.error = error
        self.onRecover = onRecover
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: OrynTokens.spaceMD) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(OrynTokens.warningAmber)
                .font(.title3)

            Text(error.localizedDescription)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)

            if error.recoveryAction != .none {
                Button(recoveryButtonTitle(for: error.recoveryAction)) {
                    onRecover(error.recoveryAction)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss alert")
        }
        .padding(OrynTokens.spaceMD)
        .background(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .fill(OrynTokens.warningAmber.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .strokeBorder(OrynTokens.warningAmber.opacity(0.35), lineWidth: 1)
        )
    }

    private func recoveryButtonTitle(for action: RecoveryAction) -> String {
        switch action {
        case .openScreenRecordingSettings: return "Screen Settings"
        case .openMicrophoneSettings: return "Mic Settings"
        case .openCameraSettings: return "Camera Settings"
        case .openSpeechRecognitionSettings: return "Speech Settings"
        case .selectAnotherSource: return "Choose Source"
        case .freeUpDiskSpace: return "Show Recordings Folder"
        case .reconnectStorageAccount: return "Reconnect Google Drive"
        case .retryUpload: return "Retry Now"
        case .checkNetworkConnection: return "Network Diagnostics"
        case .configureOAuthClientID, .openStorageSettings: return "Storage Settings"
        case .none: return "OK"
        }
    }
}

/// Live hardware-accelerated `AVCaptureVideoPreviewLayer` wrapper for camera setup preview.
public struct CameraPreviewLayerView: NSViewRepresentable {
    public let session: AVCaptureSession
    public let isMirrored: Bool

    public init(session: AVCaptureSession, isMirrored: Bool) {
        self.session = session
        self.isMirrored = isMirrored
    }

    public func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        let previewLayer = AVCaptureVideoPreviewLayer(session: session)
        previewLayer.videoGravity = .resizeAspectFill
        container.layer = previewLayer
        return container
    }

    public func updateNSView(_ nsView: NSView, context: Context) {
        if let previewLayer = nsView.layer as? AVCaptureVideoPreviewLayer {
            if previewLayer.session !== session {
                previewLayer.session = session
            }
            if let connection = previewLayer.connection, connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = isMirrored
            }
        }
    }
}

/// Interactive macOS keyboard shortcut recorder control.
/// Click to listen for any key combination (`⌥`, `⌃`, `⇧`, `⌘` + Key, or `F1`–`F20`), `Esc` to cancel, `Delete` or `×` to clear.
@MainActor
public struct ShortcutRecorderControl: View {
    public let binding: ShortcutKeyBinding?
    public var placeholder: String = "Add Shortcut"
    public var darkCapsuleStyle: Bool = false
    public let onChange: (ShortcutKeyBinding?) -> Void

    @State private var isRecording = false
    @State private var validationHint: String?
    @State private var eventMonitor: Any?

    public init(
        binding: ShortcutKeyBinding?,
        placeholder: String = "Add Shortcut",
        darkCapsuleStyle: Bool = false,
        onChange: @escaping (ShortcutKeyBinding?) -> Void
    ) {
        self.binding = binding
        self.placeholder = placeholder
        self.darkCapsuleStyle = darkCapsuleStyle
        self.onChange = onChange
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if isRecording {
                            Circle()
                                .fill(OrynTokens.recordingRed)
                                .frame(width: 7, height: 7)
                            Text("Press keys…")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(darkCapsuleStyle ? Color.white : OrynTokens.accent)
                        } else if let binding {
                            HStack(spacing: 3) {
                                ForEach(Array(binding.keyTokens.enumerated()), id: \.offset) { _, token in
                                    Text(token)
                                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 2)
                                        .background(
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .fill(darkCapsuleStyle ? Color.white.opacity(0.12) : Color.primary.opacity(0.08))
                                        )
                                }
                            }
                        } else {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 11, weight: .semibold))
                            Text(placeholder)
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                    }
                    .foregroundStyle(
                        binding == nil && !isRecording
                            ? (darkCapsuleStyle ? Color.white.opacity(0.62) : Color.secondary)
                            : (darkCapsuleStyle ? Color.white : Color.primary)
                    )
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                isRecording
                                    ? OrynTokens.accent.opacity(darkCapsuleStyle ? 0.24 : 0.14)
                                    : (darkCapsuleStyle ? Color.white.opacity(0.07) : Color(nsColor: .controlBackgroundColor))
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(
                                isRecording
                                    ? OrynTokens.accent
                                    : (darkCapsuleStyle ? Color.white.opacity(0.14) : Color.primary.opacity(0.15)),
                                lineWidth: isRecording ? 1.5 : 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .help(isRecording ? "Press your shortcut keys, or Esc to cancel" : "Click to set keyboard shortcut")

                if binding != nil && !isRecording {
                    Button {
                        validationHint = nil
                        onChange(nil)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(darkCapsuleStyle ? Color.white.opacity(0.45) : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear shortcut")
                }
            }

            if let validationHint {
                Text(validationHint)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(OrynTokens.warningAmber)
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        validationHint = nil
        isRecording = true
        GlobalShortcutManager.shared.setShortcutCaptureActive(true)
        NSApp.activate(ignoringOtherApps: true)

        removeMonitorOnly()
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            let code = UInt32(event.keyCode)

            // Escape cancels capture without closing the parent panel
            if code == 0x35 {
                stopRecording()
                return nil
            }

            // Bare Delete / Forward-Delete clears the shortcut
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            let hasAnyModifier = flags.contains(.command) || flags.contains(.option) || flags.contains(.control) || flags.contains(.shift)
            if !hasAnyModifier && (code == 0x33 || code == 0x75) {
                stopRecording()
                onChange(nil)
                return nil
            }

            if ShortcutKeyBinding.isModifierOnlyKeyCode(code) {
                return nil
            }

            let candidate = ShortcutKeyBinding(
                keyCode: code,
                control: flags.contains(.control),
                option: flags.contains(.option),
                shift: flags.contains(.shift),
                command: flags.contains(.command)
            )

            guard ShortcutKeyBinding.isSupportedKeyCode(code) else {
                validationHint = "Unsupported key — try a letter, number, or F1–F12."
                NSSound.beep()
                return nil
            }

            guard candidate.isValidGlobalShortcut else {
                validationHint = "Hold ⌥, ⌃, or ⌘ + key (e.g. ⌥⇧R)"
                NSSound.beep()
                return nil
            }

            stopRecording()
            onChange(candidate)
            return nil
        }
    }

    private func stopRecording() {
        removeMonitorOnly()
        if isRecording {
            isRecording = false
        }
        GlobalShortcutManager.shared.setShortcutCaptureActive(false)
    }

    private func removeMonitorOnly() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}
