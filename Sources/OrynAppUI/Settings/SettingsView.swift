import SwiftUI
#if canImport(OrynDomain)
import OrynDomain
#endif
#if canImport(OrynPlatform)
import OrynPlatform
#endif
#if canImport(OrynPlatform)
import OrynPlatform
#endif

/// Complete 7-section native macOS Settings window (Section 25):
/// General, Recording, Storage, Sharing, Shortcuts, Privacy, and About.
public struct SettingsView: View {
    @Bindable public var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        TabView(selection: $coordinator.selectedSettingsTab) {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag("general")

            recordingTab
                .tabItem { Label("Recording", systemImage: "record.circle") }
                .tag("recording")

            storageTab
                .tabItem { Label("Storage", systemImage: "externaldrive.badge.icloud") }
                .tag("storage")

            sharingTab
                .tabItem { Label("Sharing", systemImage: "link") }
                .tag("sharing")

            shortcutsTab
                .tabItem { Label("Shortcuts", systemImage: "command") }
                .tag("shortcuts")

            privacyTab
                .tabItem { Label("Privacy & AI", systemImage: "hand.raised") }
                .tag("privacy")

            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag("about")
        }
        .padding(OrynTokens.spaceLG)
        .frame(width: 620, height: 490)
        .onChange(of: coordinator.preferences) { _, _ in
            Task { await coordinator.savePreferences() }
        }
    }

    private var generalTab: some View {
        Form {
            Section("Dynamic Island & Screen Share Visibility") {
                Toggle("Show Oryn in Screen Share & Recordings", isOn: $coordinator.showOrynInScreenShare)
                Text(coordinator.showOrynInScreenShare
                     ? "Visible: Others CAN see Oryn when you share your screen on Zoom, Google Meet, Discord, or record."
                     : "Hidden: Oryn stays visible to you on your Mac, but is completely invisible during Screen Share and recordings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                HStack {
                    Button(coordinator.isSetupPanelVisible ? "Hide Dynamic Island Recorder" : "Show Dynamic Island Recorder") {
                        Task { await coordinator.toggleDynamicIslandPanel() }
                    }
                    Button("Snap Back to Dynamic Island") {
                        coordinator.panelController.snapActivePanelToDynamicIsland()
                    }
                    .disabled(!coordinator.isSetupPanelVisible && !coordinator.recordingStateMachine.state.isActiveSession)
                }
            }

            Section("Startup & Appearance") {
                Toggle("Launch Oryn at Login", isOn: $coordinator.preferences.launchAtLogin)
                Toggle("Show Menu Bar Item", isOn: $coordinator.preferences.showMenuBarIcon)
                Toggle("Show Upload & Share Notifications", isOn: $coordinator.preferences.showUploadNotifications)
                TextField("Default Recording Title Format", text: $coordinator.preferences.defaultTitleFormat)
                Picker("Appearance", selection: $coordinator.preferences.appearanceMode) {
                    Text("Match System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var recordingTab: some View {
        Form {
            Picker("Default Resolution", selection: $coordinator.preferences.lastRecordingConfig.quality) {
                ForEach(VideoQualityPreset.allCases) { q in Text(q.displayName).tag(q) }
            }
            Picker("Default Frame Rate", selection: $coordinator.preferences.lastRecordingConfig.frameRate) {
                ForEach(FrameRatePreset.allCases) { f in Text(f.displayName).tag(f) }
            }
            Picker("Countdown", selection: $coordinator.preferences.lastRecordingConfig.countdown) {
                ForEach(CountdownDuration.allCases) { c in Text(c.displayName).tag(c) }
            }
            Toggle("Capture Microphone by Default", isOn: $coordinator.preferences.lastRecordingConfig.audio.captureMicrophone)
            Toggle("Capture System Audio by Default", isOn: $coordinator.preferences.lastRecordingConfig.audio.captureSystemAudio)
            Toggle("Highlight Pointer", isOn: $coordinator.preferences.lastRecordingConfig.cursorEffects.highlightCursor)
            Toggle("Click Ripple Indicators", isOn: $coordinator.preferences.lastRecordingConfig.cursorEffects.showClickIndicators)

            Picker("Record the Past (Opt-In Rolling Buffer)", selection: Binding(
                get: { coordinator.preferences.rollingBufferDuration },
                set: { dur in Task { await coordinator.setRollingBufferDuration(dur) } }
            )) {
                ForEach(RollingBufferDuration.allCases) { d in Text(d.displayName).tag(d) }
            }
        }
        .formStyle(.grouped)
    }

    private var storageTab: some View {
        Form {
            Section("Google Drive Bring-Your-Own-Storage") {
                TextField("Dedicated Drive Folder Name", text: $coordinator.preferences.dedicatedGoogleFolderName)

                if let acc = coordinator.connectedGoogleAccount {
                    LabeledContent("Connected Account") {
                        Text("\(acc.displayName) (\(acc.email))")
                            .foregroundStyle(coordinator.isGoogleSessionExpired ? OrynTokens.warningAmber : OrynTokens.successGreen)
                    }
                    LabeledContent("Permission Scope") {
                        Text("drive.file only (Oryn Recordings)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if coordinator.isGoogleSessionExpired {
                        Button("Reconnect Google Drive Session…") {
                            Task { await coordinator.connectGoogleDrive() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let quota = coordinator.storageQuota, let limit = quota.limitBytes {
                        LabeledContent("Google Drive Storage") {
                            Text("\(ByteCountFormatter.string(fromByteCount: quota.usageBytes, countStyle: .file)) of \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) used")
                        }
                    }
                    Button("Disconnect Google Account") {
                        Task { await coordinator.disconnectGoogleDrive() }
                    }
                } else {
                    Button("Connect Google Drive") {
                        Task { await coordinator.connectGoogleDrive() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Section("Upload & Local Retention") {
                Toggle("Automatically Upload New Recordings When Connected", isOn: $coordinator.preferences.lastRecordingConfig.autoUploadWhenConnected)
                Toggle("Keep Local MP4 Copy After Cloud Upload", isOn: $coordinator.preferences.keepLocalCopyAfterUpload)
            }
        }
        .formStyle(.grouped)
    }

    private var sharingTab: some View {
        Form {
            Picker("Default Sharing Visibility", selection: $coordinator.preferences.lastRecordingConfig.defaultSharingVisibility) {
                ForEach(SharingVisibility.allCases) { v in Text(v.displayName).tag(v) }
            }
            Toggle("Apply Default Sharing Automatically After Upload (Explicit Consent)", isOn: $coordinator.preferences.automaticSharingAfterConsent)
            Toggle("Automatically Copy Branded Link After Publishing", isOn: $coordinator.preferences.automaticallyCopyShareLink)
            TextField("Metadata API Base URL", text: $coordinator.preferences.apiBaseURLString)
            TextField("Branded Share Base URL", text: $coordinator.preferences.shareBaseURLString)
        }
        .formStyle(.grouped)
    }

    private var shortcutsTab: some View {
        Form {
            Section {
                LabeledContent {
                    ShortcutRecorderControl(
                        binding: coordinator.preferences.shortcuts.startStop,
                        placeholder: "Add Shortcut"
                    ) { newBinding in
                        Task { await coordinator.updateShortcut(newBinding, for: .toggleRecording) }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open Oryn / Start & Stop Recording")
                            .font(.body.weight(.medium))
                        Text("Works system-wide across all apps without extra permissions.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let warning = coordinator.preferences.shortcuts.startStop?.commonConflictWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(OrynTokens.warningAmber)
                }

                LabeledContent("Quick Easy Presets") {
                    HStack(spacing: 6) {
                        ForEach(ShortcutKeyBinding.easyUnusedPresets, id: \.binding) { preset in
                            let isSelected = coordinator.preferences.shortcuts.startStop == preset.binding
                            Button(preset.binding.displayString) {
                                Task { await coordinator.updateShortcut(preset.binding, for: .toggleRecording) }
                            }
                            .buttonStyle(.bordered)
                            .tint(isSelected ? OrynTokens.accent : .primary)
                            .controlSize(.small)
                            .help(preset.label)
                        }
                    }
                }

                Toggle(
                    "Start Recording Immediately on First Press (Skip Setup Popup)",
                    isOn: Binding(
                        get: { coordinator.preferences.shortcuts.instantRecordOnShortcut },
                        set: { enabled in Task { await coordinator.setInstantRecordOnShortcut(enabled) } }
                    )
                )
            } header: {
                Text("Main Recording Shortcut (Easy & Conflict-Free)")
            }

            Section("Additional Global Shortcuts") {
                LabeledContent("Show / Hide Oryn Popup") {
                    ShortcutRecorderControl(
                        binding: coordinator.preferences.shortcuts.togglePopup,
                        placeholder: "Add Shortcut"
                    ) { newBinding in
                        Task { await coordinator.updateShortcut(newBinding, for: .toggleControlsHUD) }
                    }
                }

                LabeledContent("Pause / Resume Recording") {
                    ShortcutRecorderControl(
                        binding: coordinator.preferences.shortcuts.pauseResume,
                        placeholder: "Add Shortcut"
                    ) { newBinding in
                        Task { await coordinator.updateShortcut(newBinding, for: .pauseResume) }
                    }
                }

                LabeledContent("Copy Latest Share Link") {
                    ShortcutRecorderControl(
                        binding: coordinator.preferences.shortcuts.copyLatestLink,
                        placeholder: "Add Shortcut"
                    ) { newBinding in
                        Task { await coordinator.updateShortcut(newBinding, for: .copyLatestLink) }
                    }
                }

                HStack {
                    Spacer()
                    Button("Restore Default Shortcuts (⌥⇧R)") {
                        Task { await coordinator.resetShortcutsToDefaults() }
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var privacySectionPermissions: some View {
        Section("macOS Permissions & Screen Share") {
            LabeledContent("Screen Recording") { Text(coordinator.permissions.screenRecording.rawValue.capitalized) }
            LabeledContent("Microphone") { Text(coordinator.permissions.microphone.rawValue.capitalized) }
            LabeledContent("Camera") { Text(coordinator.permissions.camera.rawValue.capitalized) }
            Toggle("Show Oryn in Screen Share & Recordings", isOn: $coordinator.showOrynInScreenShare)
        }
    }

    private var privacyTab: some View {
        Form {
            privacySectionPermissions
            Section("On-Device Intelligence") {
                Toggle("Automatically Generate Local Transcript After Recording", isOn: $coordinator.preferences.enableLocalAI)
                LabeledContent("On-Device English Speech") {
                    Text(coordinator.aiHardwareSupport.onDeviceSpeechEnglish ? "Supported" : "Unavailable")
                }
                LabeledContent("On-Device Arabic Speech") {
                    Text(coordinator.aiHardwareSupport.onDeviceSpeechArabic ? "Supported" : "Unavailable")
                }
                LabeledContent("Apple FoundationModels (On-Device)") {
                    Text(coordinator.aiHardwareSupport.onDeviceFoundationModelAvailable ? "Available" : "Fallback Local NLP")
                }
            }
        }
        .formStyle(.grouped)
    }

    private var aboutTab: some View {
        Form {
            Section("Application") {
                HStack(spacing: OrynTokens.spaceMD) {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 52, height: 52)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(coordinator.identity.productName)
                            .font(.headline)
                        Text(coordinator.identity.tagline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                LabeledContent("Version") {
                    Text("\(AppUpdateService.currentVersionString) (Build \(AppUpdateService.currentBuildNumber))")
                }
                LabeledContent("Architecture") { Text("Zero-Video-Hosting BYOS (ScreenCaptureKit + VideoToolbox + SQLite WAL)") }
                LabeledContent("Local Library Path") {
                    Text(coordinator.recordingsDirectoryURL.path)
                        .font(.caption)
                        .textSelection(.enabled)
                }
            }

            Section("Software Updates & Distribution") {
                switch coordinator.updateStatus {
                case .idle:
                    LabeledContent("Status") {
                        Text("Automatic updates enabled")
                            .foregroundStyle(.secondary)
                    }
                case .checking:
                    LabeledContent("Status") {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Checking for updates…")
                        }
                    }
                case .upToDate(let ver, let build):
                    LabeledContent("Status") {
                        Label("Up to date (v\(ver) • \(build))", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(OrynTokens.successGreen)
                    }
                case .updateAvailable(let manifest):
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Update Available: v\(manifest.version) (Build \(manifest.buildNumber))", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(OrynTokens.accent)
                        if !manifest.releaseNotes.isEmpty {
                            Text(manifest.releaseNotes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button("Install Update & Restart") {
                            Task { await coordinator.installAvailableUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .downloading(let manifest, let progress):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Downloading v\(manifest.version)… \(Int((progress * 100).rounded()))%")
                            .font(.caption.weight(.medium))
                        ProgressView(value: progress)
                    }
                case .installing(let manifest):
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Installing v\(manifest.version) and restarting…")
                            .font(.caption.weight(.medium))
                    }
                case .failed(let message):
                    LabeledContent("Last Check") {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(OrynTokens.recordingRed)
                    }
                }

                HStack {
                    Button("Check for Updates") {
                        Task { await coordinator.checkForUpdates(userInitiated: true) }
                    }
                    Button("Copy Public Download Link") {
                        coordinator.copyAppDownloadLink()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
