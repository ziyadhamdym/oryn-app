import AppKit
import SwiftUI
#if canImport(OrynDomain)
import OrynDomain
#endif
#if canImport(OrynPlatform)
import OrynPlatform
#endif

public enum OnboardingStageFocus: String, CaseIterable, Identifiable {
    case screenRecording
    case microphone
    case camera
    case googleDrive

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "Screen"
        case .microphone: return "Mic"
        case .camera: return "Camera"
        case .googleDrive: return "Drive"
        }
    }

    var systemImage: String {
        switch self {
        case .screenRecording: return "display"
        case .microphone: return "mic.fill"
        case .camera: return "video.fill"
        case .googleDrive: return "icloud.and.arrow.up.fill"
        }
    }
}

public struct OnboardingView: View {
    @Bindable public var coordinator: AppCoordinator
    @State private var selectedFocus: OnboardingStageFocus = .screenRecording
    @State private var stageBannerText: String?

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        HStack(spacing: 0) {
            leftColumn
                .frame(width: 430)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            rightInteractiveStage
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.06, green: 0.08, blue: 0.13),
                            Color(red: 0.08, green: 0.11, blue: 0.18)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .frame(width: 940, height: 630)
        .onAppear {
            coordinator.isOnboardingVisible = true
            Task { await coordinator.syncIdlePreviewSessions() }
        }
        .onDisappear {
            coordinator.isOnboardingVisible = false
            Task { await coordinator.syncIdlePreviewSessions() }
        }
        .onChange(of: coordinator.permissions.camera) { _, newValue in
            if newValue == .granted {
                selectedFocus = .camera
                stageBannerText = "Camera opened — live preview is active."
                Task { await coordinator.syncIdlePreviewSessions() }
            }
        }
        .onChange(of: coordinator.permissions.microphone) { _, newValue in
            if newValue == .granted {
                selectedFocus = .microphone
                stageBannerText = "Microphone enabled — speak to test your voiceover."
                Task { await coordinator.syncIdlePreviewSessions() }
            }
        }
        .onChange(of: coordinator.permissions.screenRecording) { _, newValue in
            if newValue == .granted {
                selectedFocus = .screenRecording
                stageBannerText = "Screen Recording granted — display capture is ready."
            }
        }
        .onChange(of: coordinator.connectedGoogleAccount?.email) { _, newEmail in
            if let newEmail {
                selectedFocus = .googleDrive
                stageBannerText = "Google Drive attached (\(newEmail))."
            }
        }
    }

    // MARK: - Left Column (App Body + Permissions + Google Drive)

    private var leftColumn: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceLG) {
            // App Identity Header
            HStack(spacing: OrynTokens.spaceMD) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .shadow(color: OrynTokens.accent.opacity(0.25), radius: 10, y: 4)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to \(coordinator.identity.productName)")
                        .font(.title2.weight(.bold))
                    Text("Native macOS screen studio. Local-first, zero lock-in.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, OrynTokens.spaceSM)

            // Permissions List
            VStack(alignment: .leading, spacing: OrynTokens.spaceSM) {
                HStack {
                    Text("PERMISSIONS")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasPendingPermissions {
                        Button("Grant All") {
                            Task {
                                await coordinator.requestAllOnboardingPermissions()
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption.weight(.semibold))
                    }
                }

                permissionRow(
                    focus: .screenRecording,
                    title: "Screen & System Audio",
                    subtitle: "Capture displays, windows, and app audio.",
                    icon: "display",
                    state: coordinator.permissions.screenRecording,
                    onRequest: {
                        selectedFocus = .screenRecording
                        Task { await coordinator.requestScreenRecordingForOnboarding() }
                    },
                    onOpenSettings: {
                        coordinator.permissionManager.openSystemSettings(for: .openScreenRecordingSettings)
                    }
                )

                permissionRow(
                    focus: .microphone,
                    title: "Microphone",
                    subtitle: "Record voiceover narration with live levels.",
                    icon: "mic.fill",
                    state: coordinator.permissions.microphone,
                    onRequest: {
                        selectedFocus = .microphone
                        Task { await coordinator.requestMicrophoneForOnboarding() }
                    },
                    onOpenSettings: {
                        coordinator.permissionManager.openSystemSettings(for: .openMicrophoneSettings)
                    }
                )

                permissionRow(
                    focus: .camera,
                    title: "Camera",
                    subtitle: "Show your face in a picture-in-picture overlay.",
                    icon: "video.fill",
                    state: coordinator.permissions.camera,
                    onRequest: {
                        selectedFocus = .camera
                        Task { await coordinator.requestCameraForOnboarding() }
                    },
                    onOpenSettings: {
                        coordinator.permissionManager.openSystemSettings(for: .openCameraSettings)
                    }
                )
            }

            // Bottom Attach Google Drive Section
            googleDriveAttachCard

            Spacer(minLength: 4)

            // Primary Launch CTA
            VStack(spacing: OrynTokens.spaceSM) {
                Button {
                    Task { await coordinator.completeOnboarding() }
                } label: {
                    HStack(spacing: 8) {
                        Text("Finish & Launch Oryn")
                            .fontWeight(.semibold)
                        Image(systemName: "arrow.right")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Text("Oryn will open in your Dynamic Island so you can record anytime.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(OrynTokens.spaceXL)
    }

    private func permissionRow(
        focus: OnboardingStageFocus,
        title: String,
        subtitle: String,
        icon: String,
        state: PermissionGrantState,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        let isSelected = selectedFocus == focus
        return HStack(spacing: OrynTokens.spaceMD) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(statusColor(for: state).opacity(0.14))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor(for: state))
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            switch state {
            case .granted:
                StatusBadgeView(label: "Active", systemImage: "checkmark.circle.fill", tint: OrynTokens.successGreen)
            case .denied:
                Button("Settings") {
                    selectedFocus = focus
                    onOpenSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(OrynTokens.recordingRed)
            case .notDetermined:
                Button("Enable") {
                    onRequest()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .fill(isSelected ? Color.primary.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .strokeBorder(
                    isSelected ? OrynTokens.accent.opacity(0.55) : Color.primary.opacity(0.08),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedFocus = focus
        }
    }

    private var googleDriveAttachCard: some View {
        let isConnected = coordinator.connectedGoogleAccount != nil && !coordinator.isGoogleSessionExpired
        let isSelected = selectedFocus == .googleDrive

        return VStack(alignment: .leading, spacing: OrynTokens.spaceSM) {
            HStack(spacing: OrynTokens.spaceMD) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill((isConnected ? OrynTokens.successGreen : OrynTokens.accent).opacity(0.14))
                        .frame(width: 38, height: 38)
                    Image(systemName: isConnected ? "checkmark.icloud.fill" : "icloud.and.arrow.up.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isConnected ? OrynTokens.successGreen : OrynTokens.accent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("Attach Google Drive")
                        .font(.subheadline.weight(.semibold))
                    if let account = coordinator.connectedGoogleAccount, !coordinator.isGoogleSessionExpired {
                        Text(account.email)
                            .font(.caption)
                            .foregroundStyle(OrynTokens.successGreen)
                            .lineLimit(1)
                    } else {
                        Text("Auto-upload & create instant share links.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 6)

                if coordinator.isConnectingDrive {
                    ProgressView()
                        .controlSize(.small)
                } else if isConnected {
                    Button("Disconnect") {
                        selectedFocus = .googleDrive
                        Task { await coordinator.disconnectGoogleDrive() }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button(coordinator.isGoogleSessionExpired ? "Reconnect" : "Attach") {
                        selectedFocus = .googleDrive
                        Task { await coordinator.connectGoogleDrive() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .fill(isSelected ? Color.primary.opacity(0.06) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OrynTokens.radiusMD, style: .continuous)
                .strokeBorder(
                    isSelected ? OrynTokens.accent.opacity(0.55) : Color.primary.opacity(0.08),
                    lineWidth: isSelected ? 1.5 : 1
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedFocus = .googleDrive
        }
    }

    // MARK: - Right Column (Interactive Live Stage)

    private var rightInteractiveStage: some View {
        VStack(spacing: OrynTokens.spaceLG) {
            // Top stage switcher pills
            HStack(spacing: 8) {
                ForEach(OnboardingStageFocus.allCases) { focus in
                    stagePill(for: focus)
                }
            }
            .padding(.top, OrynTokens.spaceLG)

            // Live status feedback banner
            if let stageBannerText {
                HStack(spacing: 8) {
                    Circle()
                        .fill(OrynTokens.successGreen)
                        .frame(width: 7, height: 7)
                    Text(stageBannerText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(OrynTokens.successGreen.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(OrynTokens.successGreen.opacity(0.4), lineWidth: 1))
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // Interactive Preview Card
            stageContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, OrynTokens.spaceXL)

            if let activeError = coordinator.activeError {
                ErrorRecoveryBannerView(
                    error: activeError,
                    onRecover: { action in
                        coordinator.performRecovery(action)
                    },
                    onDismiss: {
                        coordinator.activeError = nil
                    }
                )
                .padding(.horizontal, OrynTokens.spaceXL)
            }

            // Readiness footer strip
            HStack(spacing: OrynTokens.spaceMD) {
                Label("\(grantedPermissionsCount)/3 Permissions Ready", systemImage: grantedPermissionsCount == 3 ? "checkmark.seal.fill" : "shield.lefthalf.filled")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(grantedPermissionsCount == 3 ? OrynTokens.successGreen : .white.opacity(0.75))

                Spacer()

                if let account = coordinator.connectedGoogleAccount, !coordinator.isGoogleSessionExpired {
                    Label("Drive: \(account.dedicatedFolderName ?? "Oryn Recordings")", systemImage: "externaldrive.fill.badge.checkmark")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(OrynTokens.successGreen)
                } else {
                    Label("Local Storage Ready", systemImage: "internaldrive.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .padding(.horizontal, OrynTokens.spaceXL)
            .padding(.bottom, OrynTokens.spaceLG)
        }
        .animation(.easeInOut(duration: 0.2), value: selectedFocus)
        .animation(.easeInOut(duration: 0.2), value: stageBannerText)
    }

    private func stagePill(for focus: OnboardingStageFocus) -> some View {
        let isSelected = selectedFocus == focus
        let dotColor = stageDotColor(for: focus)

        return Button {
            selectedFocus = focus
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Image(systemName: focus.systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(focus.title)
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.7))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.06))
            )
            .overlay(
                Capsule()
                    .strokeBorder(isSelected ? Color.white.opacity(0.32) : Color.white.opacity(0.10), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var stageContent: some View {
        switch selectedFocus {
        case .camera:
            cameraInteractiveStage
        case .microphone:
            microphoneInteractiveStage
        case .screenRecording:
            screenInteractiveStage
        case .googleDrive:
            googleDriveInteractiveStage
        }
    }

    private var cameraInteractiveStage: some View {
        VStack(spacing: OrynTokens.spaceMD) {
            if coordinator.permissions.camera == .granted {
                ZStack(alignment: .topLeading) {
                    CameraPreviewLayerView(
                        session: coordinator.recorder.cameraService.previewSession,
                        isMirrored: true
                    )
                    .frame(height: 290)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .strokeBorder(OrynTokens.successGreen.opacity(0.65), lineWidth: 2)
                    )
                    .shadow(color: OrynTokens.successGreen.opacity(0.22), radius: 18, y: 8)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(OrynTokens.successGreen)
                            .frame(width: 8, height: 8)
                        Text("CAMERA OPEN")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.65), in: Capsule())
                    .padding(12)
                }

                VStack(spacing: 4) {
                    Text(coordinator.availableCameras.first?.localizedName ?? "FaceTime / Continuity Camera")
                        .font(.headline)
                        .foregroundStyle(.white)
                    Text("Camera is live! Your picture-in-picture overlay will appear just like this.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
            } else {
                stagePlaceholderCard(
                    icon: "video.fill",
                    tint: coordinator.permissions.camera == .denied ? OrynTokens.recordingRed : OrynTokens.accent,
                    title: coordinator.permissions.camera == .denied ? "Camera Access Denied" : "Preview Your Camera",
                    description: coordinator.permissions.camera == .denied
                        ? "Allow Camera access in System Settings to enable your live picture-in-picture overlay."
                        : "Enable Camera access to see a live preview of your picture-in-picture bubble right here.",
                    buttonTitle: coordinator.permissions.camera == .denied ? "Open Camera Settings" : "Open Camera Preview",
                    action: {
                        if coordinator.permissions.camera == .denied {
                            coordinator.permissionManager.openSystemSettings(for: .openCameraSettings)
                        } else {
                            Task { await coordinator.requestCameraForOnboarding() }
                        }
                    }
                )
            }
        }
    }

    private var microphoneInteractiveStage: some View {
        VStack(spacing: OrynTokens.spaceLG) {
            if coordinator.permissions.microphone == .granted {
                VStack(spacing: OrynTokens.spaceLG) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(OrynTokens.successGreen)
                            .frame(width: 9, height: 9)
                        Text("MICROPHONE LISTENING")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(OrynTokens.successGreen)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(OrynTokens.successGreen.opacity(0.15), in: Capsule())

                    // Interactive 24-bar audio visualizer
                    HStack(alignment: .center, spacing: 5) {
                        ForEach(0..<24, id: \.self) { index in
                            let level = CGFloat(min(max(coordinator.liveMicrophoneLevel, 0.04), 1.0))
                            let centerDistance = abs(CGFloat(index) - 11.5) / 11.5
                            let waveScale = max(0.18, 1.0 - centerDistance * 0.65)
                            let barHeight = max(10, 120 * level * waveScale)
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(level > 0.8 ? OrynTokens.recordingRed : OrynTokens.successGreen)
                                .frame(width: 7, height: barHeight)
                                .animation(.spring(response: 0.14, dampingFraction: 0.7), value: coordinator.liveMicrophoneLevel)
                        }
                    }
                    .frame(height: 130)

                    LiveAudioMeterView(level: coordinator.liveMicrophoneLevel, isMuted: false)
                        .frame(maxWidth: 320)

                    VStack(spacing: 4) {
                        Text(coordinator.availableMicrophones.first?.localizedName ?? "System Microphone")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Speak into your mic — Oryn is capturing live audio levels.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(OrynTokens.spaceXL)
                .frame(maxWidth: .infinity)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(OrynTokens.successGreen.opacity(0.45), lineWidth: 1.5)
                )
            } else {
                stagePlaceholderCard(
                    icon: "mic.fill",
                    tint: coordinator.permissions.microphone == .denied ? OrynTokens.recordingRed : OrynTokens.accent,
                    title: coordinator.permissions.microphone == .denied ? "Microphone Access Denied" : "Test Your Microphone",
                    description: coordinator.permissions.microphone == .denied
                        ? "Allow Microphone access in System Settings so Oryn can capture your voiceover."
                        : "Enable your microphone to see real-time voice levels respond as you speak.",
                    buttonTitle: coordinator.permissions.microphone == .denied ? "Open Mic Settings" : "Enable Microphone",
                    action: {
                        if coordinator.permissions.microphone == .denied {
                            coordinator.permissionManager.openSystemSettings(for: .openMicrophoneSettings)
                        } else {
                            Task { await coordinator.requestMicrophoneForOnboarding() }
                        }
                    }
                )
            }
        }
    }

    private var screenInteractiveStage: some View {
        VStack(spacing: OrynTokens.spaceLG) {
            if coordinator.permissions.screenRecording == .granted {
                VStack(spacing: OrynTokens.spaceLG) {
                    // Simulated Mac screen with Dynamic Island Oryn notch
                    ZStack(alignment: .top) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.13, green: 0.18, blue: 0.28),
                                        Color(red: 0.08, green: 0.11, blue: 0.19)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(height: 210)
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(OrynTokens.successGreen.opacity(0.55), lineWidth: 1.5)
                            )

                        // Dynamic Island notch pop-up preview
                        HStack(spacing: 10) {
                            Circle()
                                .fill(OrynTokens.recordingRed)
                                .frame(width: 10, height: 10)
                            Text("Oryn Dynamic Island")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Ready")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(OrynTokens.successGreen)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(OrynTokens.successGreen.opacity(0.18), in: Capsule())
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.black, in: Capsule())
                        .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                        .padding(.top, 12)

                        VStack(spacing: 6) {
                            Spacer()
                            if let display = coordinator.shareableCatalog.displays.first {
                                Text(display.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                                Text("\(display.width) × \(display.height) · Hardware H.264 Ready")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.7))
                            } else {
                                Text("Display Ready for Capture")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .padding(.bottom, 24)
                    }

                    VStack(spacing: 4) {
                        Text("Screen Recording Active")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("Oryn can capture your display, windows, and system audio at native frame rates.")
                            .font(.callout)
                            .foregroundStyle(.white.opacity(0.72))
                            .multilineTextAlignment(.center)
                    }
                }
            } else {
                stagePlaceholderCard(
                    icon: "display",
                    tint: coordinator.permissions.screenRecording == .denied ? OrynTokens.recordingRed : OrynTokens.accent,
                    title: coordinator.permissions.screenRecording == .denied ? "Screen Recording Denied" : "Enable Screen Capture",
                    description: coordinator.permissions.screenRecording == .denied
                        ? "Toggle Oryn on in System Settings → Privacy & Security → Screen & System Audio Recording."
                        : "Grant Screen Recording access so Oryn can capture your display, windows, and system audio.",
                    buttonTitle: coordinator.permissions.screenRecording == .denied ? "Open Screen Settings" : "Enable Screen Recording",
                    action: {
                        if coordinator.permissions.screenRecording == .denied {
                            coordinator.permissionManager.openSystemSettings(for: .openScreenRecordingSettings)
                        } else {
                            Task { await coordinator.requestScreenRecordingForOnboarding() }
                        }
                    }
                )
            }
        }
    }

    private var googleDriveInteractiveStage: some View {
        VStack(spacing: OrynTokens.spaceLG) {
            if let account = coordinator.connectedGoogleAccount, !coordinator.isGoogleSessionExpired {
                VStack(spacing: OrynTokens.spaceMD) {
                    ZStack {
                        Circle()
                            .fill(OrynTokens.successGreen.opacity(0.16))
                            .frame(width: 72, height: 72)
                        Image(systemName: "checkmark.icloud.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(OrynTokens.successGreen)
                    }

                    Text("Google Drive Attached")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)

                    VStack(spacing: 6) {
                        Text(account.email)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(OrynTokens.successGreen)
                        Text("Destination folder: \(account.dedicatedFolderName ?? "Oryn Recordings")")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                        if let remaining = coordinator.storageQuota?.remainingBytes {
                            Text("Available Drive space: \(ByteCountFormatter.string(fromByteCount: remaining, countStyle: .file))")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }

                    Text("Recordings will upload directly from your Mac to your Drive and generate an instant share link.")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
                .padding(OrynTokens.spaceXL)
                .frame(maxWidth: .infinity)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(OrynTokens.successGreen.opacity(0.45), lineWidth: 1.5)
                )
            } else {
                stagePlaceholderCard(
                    icon: "icloud.and.arrow.up.fill",
                    tint: OrynTokens.accent,
                    title: "Attach Your Google Drive",
                    description: "Sign in with Google to save recordings directly into your own Drive folder (`drive.file` scope only) with instant shareable links.",
                    buttonTitle: coordinator.isConnectingDrive ? "Connecting…" : "Connect Google Drive",
                    isBusy: coordinator.isConnectingDrive,
                    action: {
                        Task { await coordinator.connectGoogleDrive() }
                    }
                )
            }
        }
    }

    private func stagePlaceholderCard(
        icon: String,
        tint: Color,
        title: String,
        description: String,
        buttonTitle: String,
        isBusy: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: OrynTokens.spaceMD) {
            ZStack {
                Circle()
                    .fill(tint.opacity(0.16))
                    .frame(width: 72, height: 72)
                Image(systemName: icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(tint)
            }

            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            Text(description)
                .font(.callout)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)

            Button(action: action) {
                HStack(spacing: 8) {
                    if isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Text(buttonTitle)
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
            .disabled(isBusy)
        }
        .padding(OrynTokens.spaceXXL)
        .frame(maxWidth: .infinity)
        .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private var hasPendingPermissions: Bool {
        coordinator.permissions.screenRecording != .granted
            || coordinator.permissions.microphone != .granted
            || coordinator.permissions.camera != .granted
    }

    private var grantedPermissionsCount: Int {
        [
            coordinator.permissions.screenRecording == .granted,
            coordinator.permissions.microphone == .granted,
            coordinator.permissions.camera == .granted
        ].filter { $0 }.count
    }

    private func statusColor(for state: PermissionGrantState) -> Color {
        switch state {
        case .granted: return OrynTokens.successGreen
        case .denied: return OrynTokens.recordingRed
        case .notDetermined: return OrynTokens.accent
        }
    }

    private func stageDotColor(for focus: OnboardingStageFocus) -> Color {
        switch focus {
        case .screenRecording: return statusColor(for: coordinator.permissions.screenRecording)
        case .microphone: return statusColor(for: coordinator.permissions.microphone)
        case .camera: return statusColor(for: coordinator.permissions.camera)
        case .googleDrive:
            let connected = coordinator.connectedGoogleAccount != nil && !coordinator.isGoogleSessionExpired
            return connected ? OrynTokens.successGreen : .white.opacity(0.35)
        }
    }
}

public struct MenuBarPopoverView: View {
    @Bindable public var coordinator: AppCoordinator
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Group {
            if coordinator.recordingStateMachine.state.isActiveSession {
                FloatingRecordingHUDView(coordinator: coordinator)
            } else {
                QuickRecorderPanelView(
                    coordinator: coordinator,
                    openLibrary: {
                        dismiss()
                        openWindow(id: "main-workspace")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                )
            }
        }
        .background(MenuControlWindowReader(coordinator: coordinator))
        .onAppear {
            coordinator.isMenuBarPopoverVisible = true
        }
        .onDisappear {
            coordinator.isMenuBarPopoverVisible = false
        }
        .onChange(of: coordinator.recordingStateMachine.state.isActiveSession) { _, active in
            if active { dismiss() }
        }
    }
}

private struct MenuControlWindowReader: NSViewRepresentable {
    let coordinator: AppCoordinator

    func makeNSView(context: Context) -> WindowReader {
        let view = WindowReader()
        view.coordinator = coordinator
        return view
    }

    func updateNSView(_ nsView: WindowReader, context: Context) {}

    final class WindowReader: NSView {
        weak var coordinator: AppCoordinator?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { coordinator?.menuControlWindowNumber = window.windowNumber }
        }
    }
}
