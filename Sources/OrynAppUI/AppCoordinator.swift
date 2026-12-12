import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
#if canImport(OrynDomain)
import OrynDomain
#endif
#if canImport(OrynPersistence)
import OrynPersistence
#endif
#if canImport(OrynPlatform)
import OrynPlatform
#endif

public enum PopupSurfaceMode: String, Sendable, Equatable {
    case recorder
    case videos
    case shortcuts
}

/// Single `@MainActor` coordinator binding domain state machines, local SQLite repositories,
/// ScreenCaptureKit recording engine, Google Drive resumable upload queue, sharing API, and on-device AI.
@MainActor
@Observable
public final class AppCoordinator {
    public let identity: ProductIdentity
    public private(set) var recordingStateMachine = RecordingStateMachine()
    public var preferences = AppPreferences()

    public private(set) var recordings: [Recording] = []
    public var selectedRecordingID: UUID?
    public var searchQuery: String = "" { didSet { Task { await refreshLibrary() } } }
    public var filterScope: RecordingFilterScope = .all { didSet { Task { await refreshLibrary() } } }
    public var sortOrder: RecordingSortOrder = .newestFirst { didSet { Task { await refreshLibrary() } } }

    public private(set) var uploadProgressByID: [UUID: UploadProgressSnapshot] = [:]
    public private(set) var connectedGoogleAccount: ConnectedAccountProfile?
    public private(set) var isGoogleSessionExpired: Bool = false
    public private(set) var storageQuota: StorageQuotaSnapshot?
    public private(set) var isOnline: Bool = true

    public private(set) var permissions = PermissionSnapshot()
    public private(set) var shareableCatalog = ShareableCatalog()
    public private(set) var availableCameras: [MediaInputDeviceDescriptor] = []
    public private(set) var availableMicrophones: [MediaInputDeviceDescriptor] = []

    public private(set) var elapsedDuration: TimeInterval = 0
    public private(set) var liveMicrophoneLevel: Float = 0
    public private(set) var isRollingBufferActive: Bool = false

    public var isAnnotationModeEnabled: Bool = false {
        didSet { updateAnnotationOverlayVisibility() }
    }
    public var activeAnnotationTool: AnnotationToolKind = .pen
    public var activeAnnotationColorHex: String = "#FF3B30"
    public private(set) var liveAnnotationStrokes: [AnnotationStroke] = []

    public var isShowingConfigSheet = false
    public var popupMode: PopupSurfaceMode = .recorder {
        didSet {
            Task { @MainActor in
                panelController.updateSetupSizeIfNeeded()
                await syncIdlePreviewSessions()
            }
        }
    }
    public var isMenuBarPopoverVisible: Bool = false {
        didSet {
            Task { @MainActor in await syncIdlePreviewSessions() }
        }
    }
    public var isOnboardingVisible: Bool = false {
        didSet {
            Task { @MainActor in await syncIdlePreviewSessions() }
        }
    }
    @ObservationIgnored private var onboardingWindow: NSWindow?
    public private(set) var isSetupPanelVisible: Bool = false
    public private(set) var isPanelDockedToDynamicIsland: Bool = true
    public private(set) var dynamicIslandMetrics: DynamicIslandMetrics = .current()
    public private(set) var activeSessionTitle: String?
    public private(set) var isReadyToRecord = false
    public private(set) var isPreparingRecording = false
    public private(set) var isRefreshingSources = false
    public private(set) var latestCapture: Recording?
    public private(set) var latestSharedRecording: Recording?
    public private(set) var liveRecordingConfiguration: RecordingConfiguration?
    public private(set) var isSwitchingLiveCamera = false
    public private(set) var isConnectingDrive = false
    @ObservationIgnored var menuControlWindowNumber: Int?

    public var uploadsNewRecordings: Bool {
        connectedGoogleAccount != nil
            && !isGoogleSessionExpired
            && preferences.lastRecordingConfig.destinationProvider == .googleDrive
            && preferences.lastRecordingConfig.autoUploadWhenConnected
    }

    /// Controls whether Oryn's Dynamic Island / floating recorder is visible during Screen Share (Zoom, Meet, etc.) and recordings.
    public var showOrynInScreenShare: Bool {
        get { !preferences.lastRecordingConfig.privacy.excludeOwnFloatingControls }
        set {
            preferences.lastRecordingConfig.privacy.excludeOwnFloatingControls = !newValue
            panelController.setVisibleInScreenShare(newValue)
            Task { await savePreferences() }
        }
    }
    public var selectedSettingsTab: String = "general"
    public var activeError: OrynError?
    public var statusToastMessage: String?
    public private(set) var updateStatus: AppUpdateStatus = .idle

    // Collaboration state for selected recording
    public private(set) var activeComments: [VideoComment] = []
    public private(set) var activeQuestions: [InteractiveQuestion] = []
    public private(set) var activeTasks: [ActionTaskItem] = []
    public private(set) var isAnalyzingAI: Bool = false
    public private(set) var isPreparingAILink = false
    public private(set) var aiHardwareSupport = LocalIntelligenceService.HardwareSupportReport(
        onDeviceSpeechEnglish: false,
        onDeviceSpeechArabic: false,
        onDeviceFoundationModelAvailable: false
    )

    public let recorder: NativeScreenRecorder
    public let rollingBuffer = RollingBufferController()
    public let permissionManager = PermissionManager()
    public let panelController = FloatingPanelController()
    public let notificationService = NotificationService()
    public let aiService = LocalIntelligenceService()
    public let updateService = AppUpdateService()

    private var database: SQLiteDatabase?
    private var recordingRepo: RecordingRepository?
    private var uploadQueueRepo: UploadQueueRepository?
    private var preferencesStore: PreferencesStore?
    private let credentialStore: CredentialStoreProtocol
    private var googleAuthService: GoogleDriveAuthService
    private var googleDriveProvider: GoogleDriveProvider
    private var sharingClient: SharingAPIClient
    private var uploadCoordinator: UploadQueueCoordinator?

    private var activeTempOutputURL: URL?
    private var recordingBeingReplacedID: UUID?
    private var meterAndTimerTask: Task<Void, Never>?
    private var periodicUpdateCheckTask: Task<Void, Never>?
    private var appDidBecomeActiveObserver: NSObjectProtocol?
    private var didStartBootstrap = false

    public let appDataDirectoryURL: URL
    public let recordingsDirectoryURL: URL
    public let thumbnailsDirectoryURL: URL

    public init(
        identity: ProductIdentity = .default,
        credentialStore: CredentialStoreProtocol = KeychainCredentialStore()
    ) {
        self.identity = identity
        self.credentialStore = credentialStore
        self.recorder = NativeScreenRecorder()

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        self.appDataDirectoryURL = appSupport.appendingPathComponent(identity.productName, isDirectory: true)
        self.recordingsDirectoryURL = appDataDirectoryURL.appendingPathComponent("Recordings", isDirectory: true)
        self.thumbnailsDirectoryURL = appDataDirectoryURL.appendingPathComponent("Thumbnails", isDirectory: true)

        let auth = GoogleDriveAuthService(credentialStore: credentialStore)
        self.googleAuthService = auth
        self.googleDriveProvider = GoogleDriveProvider(authService: auth, credentialStore: credentialStore)
        self.sharingClient = SharingAPIClient(credentialStore: credentialStore)
    }

    public var selectedRecording: Recording? {
        guard let id = selectedRecordingID else { return recordings.first }
        return recordings.first(where: { $0.id == id })
    }

    public func bootstrap() async {
        guard !didStartBootstrap else { return }
        didStartBootstrap = true
        do {
            try FileManager.default.createDirectory(at: recordingsDirectoryURL, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: thumbnailsDirectoryURL, withIntermediateDirectories: true)

            let dbURL = appDataDirectoryURL.appendingPathComponent("oryn.sqlite")
            let db = try SQLiteDatabase(databaseURL: dbURL)
            let recRepo = RecordingRepository(database: db)
            let qRepo = UploadQueueRepository(database: db)
            let prefStore = PreferencesStore(database: db)

            self.database = db
            self.recordingRepo = recRepo
            self.uploadQueueRepo = qRepo
            self.preferencesStore = prefStore

            var loadedPrefs = try await prefStore.load()
            var didMigratePrefs = false
            if loadedPrefs.defaultTitleFormat == "Oryn Recording — {date} {time}" {
                loadedPrefs.defaultTitleFormat = "Record {n}"
                didMigratePrefs = true
            }
            if loadedPrefs.apiBaseURLString == "http://127.0.0.1:8787" || loadedPrefs.apiBaseURLString == "http://localhost:8787" {
                loadedPrefs.apiBaseURLString = identity.defaultAPIBaseURL.absoluteString
                didMigratePrefs = true
            }
            if loadedPrefs.shareBaseURLString == "http://127.0.0.1:8787" || loadedPrefs.shareBaseURLString == "http://localhost:8787" {
                loadedPrefs.shareBaseURLString = identity.defaultShareBaseURL.absoluteString
                didMigratePrefs = true
            }
            if !loadedPrefs.automaticSharingAfterConsent && loadedPrefs.lastRecordingConfig.defaultSharingVisibility == .privateAccess {
                loadedPrefs.automaticSharingAfterConsent = true
                loadedPrefs.lastRecordingConfig.defaultSharingVisibility = .anyoneWithLink
                didMigratePrefs = true
            }

            self.connectedGoogleAccount = await googleAuthService.currentAccountProfile()
            if self.connectedGoogleAccount != nil {
                let hasTokens = await googleAuthService.hasStoredTokens()
                self.isGoogleSessionExpired = !hasTokens
                if !self.isGoogleSessionExpired && loadedPrefs.lastRecordingConfig.autoUploadWhenConnected && loadedPrefs.lastRecordingConfig.destinationProvider == .localOnly {
                    loadedPrefs.lastRecordingConfig.destinationProvider = .googleDrive
                    didMigratePrefs = true
                }
            }
            self.preferences = loadedPrefs
            panelController.setVisibleInScreenShare(!loadedPrefs.lastRecordingConfig.privacy.excludeOwnFloatingControls)
            if didMigratePrefs {
                try? await prefStore.save(loadedPrefs)
            }

            if let apiURL = URL(string: loadedPrefs.apiBaseURLString),
               let shareURL = URL(string: loadedPrefs.shareBaseURLString) {
                await sharingClient.updateEndpoints(apiBaseURL: apiURL, shareBaseURL: shareURL)
                Task { await CompanionServerManager.shared.ensureRunningIfLocal(apiBaseURL: apiURL) }
            }

            self.permissions = permissionManager.currentSnapshot()
            self.availableCameras = recorder.cameraService.availableCameras()
            self.availableMicrophones = recorder.audioService.availableMicrophones()
            self.aiHardwareSupport = await aiService.checkHardwareCapabilities()

            panelController.onSetupVisibilityChanged = { [weak self] visible in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isSetupPanelVisible = visible
                    await self.syncIdlePreviewSessions()
                }
            }
            panelController.onDockingStateChanged = { [weak self] docked, metrics in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isPanelDockedToDynamicIsland = docked
                    self.dynamicIslandMetrics = metrics
                }
            }

            recorder.cameraService.setDeviceListChangeHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refreshPermissionsAndDevices()
                }
            }
            recorder.audioService.setDeviceListChangeHandler { [weak self] in
                Task { @MainActor [weak self] in
                    self?.refreshPermissionsAndDevices()
                }
            }

            let coordinator = UploadQueueCoordinator(
                recordingRepo: recRepo,
                queueRepo: qRepo,
                preferencesStore: prefStore,
                googleDriveProvider: googleDriveProvider,
                sharingClient: sharingClient,
                credentialStore: credentialStore
            )
            await coordinator.configureCallbacks(
                onRecordingUpdated: { [weak self] updatedRec, progress in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if let progress {
                            self.uploadProgressByID[updatedRec.id] = progress
                        } else {
                            self.uploadProgressByID.removeValue(forKey: updatedRec.id)
                        }
                        if self.latestCapture?.id == updatedRec.id {
                            self.latestCapture = updatedRec
                        }
                        if case .waitingForAuthentication = updatedRec.uploadState {
                            self.isGoogleSessionExpired = true
                        }
                        await self.refreshLibrary()
                    }
                },
                onShareCompleted: { [weak self] sharedRec in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if self.preferences.automaticallyCopyShareLink,
                           let link = sharedRec.brandedShareURL {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(link, forType: .string)
                            self.showToast("Share link ready & copied to clipboard")
                        }
                        if self.preferences.showUploadNotifications {
                            self.notificationService.postNotification(
                                title: "\(self.identity.productName) — Link Ready",
                                body: sharedRec.brandedShareURL ?? "Uploaded to Google Drive."
                            )
                        }
                    }
                }
            )
            self.uploadCoordinator = coordinator
            latestCapture = try await recRepo.fetchAll().first
            await coordinator.startMonitoringAndRecoverQueue()
            await refreshLibrary()

            if self.selectedRecordingID == nil {
                self.selectedRecordingID = self.recordings.first?.id
            }

            // Wire global hotkeys
            GlobalShortcutManager.shared.onActionTriggered = { [weak self] action in
                guard let self else { return }
                switch action {
                case .toggleRecording:
                    if self.recordingStateMachine.state.isActiveSession {
                        if case .countingDown = self.recordingStateMachine.state {
                            Task { await self.cancelRecording() }
                        } else {
                            Task { await self.stopRecording() }
                        }
                    } else if self.preferences.shortcuts.instantRecordOnShortcut
                                || self.panelController.isSetupVisible
                                || self.isMenuBarPopoverVisible {
                        Task {
                            await self.startRecordingFlow(
                                sharingVisibility: self.uploadsNewRecordings ? .anyoneWithLink : .privateAccess
                            )
                        }
                    } else {
                        Task { await self.openRecordingSetup() }
                    }
                case .pauseResume:
                    self.togglePauseResume()
                case .toggleControlsHUD:
                    if self.recordingStateMachine.state.isActiveSession {
                        self.showFloatingControlsHUD()
                    } else if self.panelController.isSetupVisible {
                        self.panelController.hideSetup()
                    } else {
                        Task { await self.openRecordingSetup() }
                    }
                case .copyLatestLink:
                    self.copyLatestShareLink()
                }
            }
            GlobalShortcutManager.shared.apply(configuration: preferences.shortcuts)

            // Device disconnect resilience
            recorder.cameraService.setDisconnectHandler { [weak self] camName in
                Task { @MainActor [weak self] in
                    self?.liveCameraEnabled = false
                    self?.activeError = .cameraDisconnected(deviceName: camName)
                }
            }

            isReadyToRecord = true

            appDidBecomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleApplicationDidBecomeActive()
                }
            }

            // Quietly ensure capture permissions (Screen, Camera including iPhone Continuity, Microphone) on app launch
            // so Oryn has full access to screen and camera without popping open any UI window automatically.
            Task { @MainActor [weak self] in
                await self?.ensureStartupCapturePermissionsQuietly()
            }

            startPeriodicUpdateChecks()
        } catch let err as OrynError {
            self.activeError = err
        } catch {
            self.activeError = .persistenceFailure(reason: error.localizedDescription)
        }
    }

    public func shutdown() async {
        periodicUpdateCheckTask?.cancel()
        periodicUpdateCheckTask = nil
        if let appDidBecomeActiveObserver {
            NotificationCenter.default.removeObserver(appDidBecomeActiveObserver)
            self.appDidBecomeActiveObserver = nil
        }
        stopLiveTimers()
        recorder.cameraService.stopCapture()
        recorder.audioService.stopMicrophoneCapture()
        await CompanionServerManager.shared.stopIfManaged()
    }

    private func handleApplicationDidBecomeActive() async {
        guard didStartBootstrap, !recordingStateMachine.state.isActiveSession, !isPreparingRecording else { return }
        let hadScreenGranted = permissions.screenRecording == .granted
        let nowScreenGranted = await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: false)
        refreshPermissionsAndDevices()

        if nowScreenGranted, activeError == .screenRecordingPermissionDenied {
            activeError = nil
        }
        if permissions.microphone == .granted, activeError == .microphonePermissionDenied {
            activeError = nil
        }
        if permissions.camera == .granted, activeError == .cameraPermissionDenied {
            activeError = nil
        }

        if nowScreenGranted && (!hadScreenGranted || shareableCatalog.displays.isEmpty) {
            try? await refreshSources()
            selectDefaultDisplayIfNeeded()
        }
        if isReadyRecorderPopupVisible {
            await syncIdlePreviewSessions()
        }
    }

    private func ensureStartupCapturePermissionsQuietly() async {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        // Check already-granted permissions silently on background launch without firing surprise OS popups;
        // permissions are requested in context only when the user opens the recorder or starts capturing.
        _ = await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: false)
        refreshPermissionsAndDevices()
        if permissions.camera == .denied {
            preferences.lastRecordingConfig.camera.isEnabled = false
        }
        if permissions.microphone == .denied {
            preferences.lastRecordingConfig.audio.captureMicrophone = false
        }
        if permissions.screenRecording == .granted {
            try? await refreshSources()
            selectDefaultDisplayIfNeeded()
        }
    }

    public func selectDefaultDisplayIfNeeded() {
        if case .entireDisplay(let id, _, _, _) = preferences.lastRecordingConfig.source {
            if id == 0 || !shareableCatalog.displays.contains(where: { $0.id == id }) {
                if let first = shareableCatalog.displays.first {
                    preferences.lastRecordingConfig.source = .entireDisplay(
                        displayID: first.id,
                        displayName: first.name,
                        width: first.width,
                        height: first.height
                    )
                }
            }
        }
    }

    public func handleRunningAppActivation() async {
        if recordingStateMachine.state.isActiveSession {
            showFloatingControlsHUD()
            return
        }
        if panelController.isSetupVisible {
            panelController.hideSetup()
        } else {
            popupMode = .recorder
            await openRecordingSetup()
        }
    }

    public func openFullLibraryWindow(selecting recordingID: UUID? = nil) {
        if let recordingID {
            selectedRecordingID = recordingID
        }
        panelController.hideSetup()
        EnvironmentValues().openWindow(id: "main-workspace")
        NSApp.activate(ignoringOtherApps: true)
    }

    public func savePreferences() async {
        GlobalShortcutManager.shared.apply(configuration: preferences.shortcuts)
        panelController.setVisibleInScreenShare(!preferences.lastRecordingConfig.privacy.excludeOwnFloatingControls)
        try? await preferencesStore?.save(preferences)
        if let apiURL = URL(string: preferences.apiBaseURLString),
           let shareURL = URL(string: preferences.shareBaseURLString) {
            await sharingClient.updateEndpoints(apiBaseURL: apiURL, shareBaseURL: shareURL)
        }
        if preferences.launchAtLogin {
            try? SMAppService.mainApp.register()
        } else {
            try? await SMAppService.mainApp.unregister()
        }
    }

    // MARK: - Custom Global Shortcuts

    public func shortcutBinding(for action: GlobalShortcutAction) -> ShortcutKeyBinding? {
        switch action {
        case .toggleRecording: return preferences.shortcuts.startStop
        case .pauseResume: return preferences.shortcuts.pauseResume
        case .toggleControlsHUD: return preferences.shortcuts.togglePopup
        case .copyLatestLink: return preferences.shortcuts.copyLatestLink
        }
    }

    public func updateShortcut(_ binding: ShortcutKeyBinding?, for action: GlobalShortcutAction) async {
        if let binding, !binding.isValidGlobalShortcut { return }
        var updated = preferences.shortcuts

        // Automatically clear any duplicate binding across the other actions so two actions never collide
        if let binding {
            if action != .toggleRecording, updated.startStop == binding { updated.startStop = nil }
            if action != .pauseResume, updated.pauseResume == binding { updated.pauseResume = nil }
            if action != .toggleControlsHUD, updated.togglePopup == binding { updated.togglePopup = nil }
            if action != .copyLatestLink, updated.copyLatestLink == binding { updated.copyLatestLink = nil }
        }

        switch action {
        case .toggleRecording: updated.startStop = binding
        case .pauseResume: updated.pauseResume = binding
        case .toggleControlsHUD: updated.togglePopup = binding
        case .copyLatestLink: updated.copyLatestLink = binding
        }

        preferences.shortcuts = updated
        await savePreferences()
        if let binding {
            showToast("Shortcut set to \(binding.displayString)")
        } else {
            showToast("Shortcut cleared")
        }
    }

    public func setInstantRecordOnShortcut(_ enabled: Bool) async {
        preferences.shortcuts.instantRecordOnShortcut = enabled
        await savePreferences()
    }

    public func resetShortcutsToDefaults() async {
        preferences.shortcuts = ShortcutConfiguration()
        await savePreferences()
        showToast("Restored default shortcuts (\(ShortcutKeyBinding.defaultStartStop.displayString))")
    }

    public func presentOnboardingWindow() {
        if let existing = onboardingWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: OnboardingView(coordinator: self))
        let window = NSWindow(contentViewController: hosting)
        window.title = "Welcome to \(identity.productName)"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.setContentSize(NSSize(width: 940, height: 630))
        window.center()
        window.isReleasedWhenClosed = false
        self.onboardingWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func closeOnboardingWindow() {
        isOnboardingVisible = false
        onboardingWindow?.close()
        onboardingWindow = nil
    }

    public func completeOnboarding() async {
        preferences.hasCompletedOnboarding = true
        await savePreferences()
        closeOnboardingWindow()
        await openRecordingSetup()
    }

    public func requestScreenRecordingForOnboarding() async {
        activeError = nil
        let granted = await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: true)
        refreshPermissionsAndDevices()
        if granted {
            try? await refreshSources()
            selectDefaultDisplayIfNeeded()
        }
    }

    public func requestMicrophoneForOnboarding() async {
        activeError = nil
        let granted = await permissionManager.ensureMicrophonePermission()
        refreshPermissionsAndDevices()
        if granted {
            preferences.lastRecordingConfig.audio.captureMicrophone = true
            await syncIdlePreviewSessions()
        }
    }

    public func requestCameraForOnboarding() async {
        activeError = nil
        let granted = await permissionManager.ensureCameraPermission()
        refreshPermissionsAndDevices()
        if granted {
            preferences.lastRecordingConfig.camera.isEnabled = true
            await syncIdlePreviewSessions()
        }
    }

    public func requestAllOnboardingPermissions() async {
        await requestScreenRecordingForOnboarding()
        await requestMicrophoneForOnboarding()
        await requestCameraForOnboarding()
    }

    // MARK: - Permissions & Sources

    public func refreshPermissionsAndDevices() {
        permissions = permissionManager.currentSnapshot()
        availableCameras = recorder.cameraService.availableCameras()
        availableMicrophones = recorder.audioService.availableMicrophones()
    }

    public func requestAllConfiguredPermissions() async -> Bool {
        guard !isPreparingRecording, !recordingStateMachine.state.isActiveSession else { return false }
        return await ensureRecordingPermissions(for: preferences.lastRecordingConfig)
    }

    private func ensureRecordingPermissions(for configuration: RecordingConfiguration) async -> Bool {
        defer { refreshPermissionsAndDevices() }
        guard await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: true) else {
            activeError = .screenRecordingPermissionDenied
            return false
        }
        if configuration.audio.captureMicrophone, !(await permissionManager.ensureMicrophonePermission()) {
            activeError = .microphonePermissionDenied
            return false
        }
        if configuration.camera.isEnabled, !(await permissionManager.ensureCameraPermission()) {
            activeError = .cameraPermissionDenied
            return false
        }
        return true
    }

    public func refreshSources() async throws {
        shareableCatalog = try await recorder.refreshShareableCatalog()
        permissionManager.markScreenRecordingGranted()
        permissions = permissionManager.currentSnapshot()
        if activeError == .screenRecordingPermissionDenied {
            activeError = nil
        }
    }

    public func loadQuickCaptureSources(requestPermission: Bool = false) async {
        guard !isRefreshingSources, !recordingStateMachine.state.isActiveSession else { return }
        isRefreshingSources = true
        defer { isRefreshingSources = false }
        refreshPermissionsAndDevices()
        if requestPermission {
            activeError = nil
            guard await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: true) else {
                activeError = .screenRecordingPermissionDenied
                return
            }
        } else if permissions.screenRecording != .granted {
            let recovered = await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: false)
            refreshPermissionsAndDevices()
            guard recovered else { return }
        }
        do {
            try await refreshSources()
            selectDefaultDisplayIfNeeded()
        } catch {
            if requestPermission {
                activeError = .sourceUnavailable(reason: error.localizedDescription)
            }
        }
        refreshPermissionsAndDevices()
        await syncIdlePreviewSessions()
    }

    public var isReadyRecorderPopupVisible: Bool {
        (isSetupPanelVisible || isMenuBarPopoverVisible)
            && popupMode == .recorder
            && !recordingStateMachine.state.isActiveSession
            && !isPreparingRecording
    }

    public func syncIdlePreviewSessions() async {
        guard !recordingStateMachine.state.isActiveSession, !isPreparingRecording else { return }

        if isOnboardingVisible {
            let cfg = preferences.lastRecordingConfig
            if permissions.camera == .granted {
                try? await recorder.cameraService.startCapture(deviceUniqueID: cfg.camera.deviceUniqueID)
            } else {
                recorder.cameraService.stopCapture()
            }

            if permissions.microphone == .granted {
                try? await recorder.audioService.startMicrophoneCapture(
                    deviceUniqueID: cfg.audio.microphoneDeviceUniqueID,
                    initiallyMuted: false
                )
                startLiveTimers()
            } else {
                recorder.audioService.stopMicrophoneCapture()
                stopLiveTimers()
            }
            return
        }

        if isReadyRecorderPopupVisible {
            let cfg = preferences.lastRecordingConfig
            if cfg.camera.isEnabled {
                let camOK = await permissionManager.ensureCameraPermission()
                refreshPermissionsAndDevices()
                if camOK {
                    try? await recorder.cameraService.startCapture(deviceUniqueID: cfg.camera.deviceUniqueID)
                } else {
                    preferences.lastRecordingConfig.camera.isEnabled = false
                }
            } else {
                recorder.cameraService.stopCapture()
            }

            if cfg.audio.captureMicrophone {
                let micOK = await permissionManager.ensureMicrophonePermission()
                refreshPermissionsAndDevices()
                if micOK {
                    try? await recorder.audioService.startMicrophoneCapture(
                        deviceUniqueID: cfg.audio.microphoneDeviceUniqueID,
                        initiallyMuted: false
                    )
                    startLiveTimers()
                } else {
                    preferences.lastRecordingConfig.audio.captureMicrophone = false
                    recorder.audioService.stopMicrophoneCapture()
                    stopLiveTimers()
                }
            } else {
                recorder.audioService.stopMicrophoneCapture()
                stopLiveTimers()
            }
        } else {
            recorder.cameraService.stopCapture()
            recorder.audioService.stopMicrophoneCapture()
            stopLiveTimers()
        }
    }

    public func openRecordingSetup() async {
        if recordingStateMachine.state.isActiveSession {
            showFloatingControlsHUD()
            return
        }
        popupMode = .recorder
        panelController.showSetup(contentView: DraggableHostingView(rootView: QuickRecorderPanelView(
            coordinator: self,
            close: { [weak self] in self?.panelController.hideSetup() },
            openLibrary: { [weak self] in self?.openFullLibraryWindow() }
        )))
        await syncIdlePreviewSessions()
    }

    public func toggleDynamicIslandPanel() async {
        if recordingStateMachine.state.isActiveSession {
            if panelController.isHUDVisible {
                panelController.snapActivePanelToDynamicIsland()
            } else {
                showFloatingControlsHUD()
            }
            return
        }
        if panelController.isSetupVisible {
            panelController.hideSetup()
        } else {
            await openRecordingSetup()
        }
    }

    // MARK: - Recording Lifecycle Controls

    public func startRecordingFlow(
        replacingRecording: Recording? = nil,
        sharingVisibility: SharingVisibility? = nil
    ) async {
        guard isReadyToRecord, !isPreparingRecording, !recordingStateMachine.state.isActiveSession else { return }
        isPreparingRecording = true
        defer { isPreparingRecording = false }
        activeError = nil
        var configuration = preferences.lastRecordingConfig
        guard await ensureRecordingPermissions(for: configuration) else {
            if !panelController.isSetupVisible && !isMenuBarPopoverVisible {
                await openRecordingSetup()
            }
            return
        }

        if case .entireDisplay(let selectedID, _, _, _) = configuration.source {
            if shareableCatalog.displays.isEmpty { try? await refreshSources() }
            if selectedID == 0 || !shareableCatalog.displays.contains(where: { $0.id == selectedID }) {
                guard let display = shareableCatalog.displays.first else {
                    activeError = .noAvailableRecordingSource
                    return
                }
                configuration.source = .entireDisplay(
                    displayID: display.id, displayName: display.name, width: display.width, height: display.height
                )
            }
        }

        // Ensure automatic Google Drive upload + shareable Oryn link when Google Drive is connected
        if connectedGoogleAccount != nil && !isGoogleSessionExpired && configuration.autoUploadWhenConnected {
            configuration.destinationProvider = .googleDrive
        }
        configuration.defaultSharingVisibility = sharingVisibility ?? configuration.defaultSharingVisibility
        configuration.audio.isMicrophoneMuted = false
        liveRecordingConfiguration = configuration
        liveCameraEnabled = nil
        recordingBeingReplacedID = replacingRecording?.id
        activeSessionTitle = replacingRecording?.title ?? formattedRecordingTitle()

        do {
            let menuWindow = menuControlWindowNumber
            try recordingStateMachine.apply(.sourceConfirmed)
            await savePreferences()
            isShowingConfigSheet = false
            panelController.hideSetup()
            showFloatingControlsHUD()

            let countdownSecs = configuration.countdown.rawValue
            if countdownSecs > 0 {
                try recordingStateMachine.apply(.startCountdown(seconds: countdownSecs))
                for remaining in stride(from: countdownSecs, through: 1, by: -1) {
                    try recordingStateMachine.apply(.countdownTick(secondsRemaining: remaining))
                    try await Task.sleep(for: .seconds(1))
                }
            }

            let tempURL = recordingsDirectoryURL.appendingPathComponent("oryn-\(UUID().uuidString).mp4")
            activeTempOutputURL = tempURL
            try await recorder.startRecording(
                configuration: configuration,
                outputURL: tempURL,
                excludedControlWindowNumbers: panelController.activeControlWindowNumbers + [menuWindow].compactMap { $0 },
                onUnexpectedInterruption: { [weak self] interruptionErr in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.activeError = interruptionErr
                        await self.stopRecording()
                    }
                }
            )

            try recordingStateMachine.apply(.beginRecording(at: Date()))
            startLiveTimers()
        } catch {
            await recorder.cancelAndDiscard()
            if let url = activeTempOutputURL {
                try? FileManager.default.removeItem(at: url)
            }
            activeTempOutputURL = nil
            liveRecordingConfiguration = nil
            recordingBeingReplacedID = nil
            activeSessionTitle = nil
            let wrapped = error as? OrynError ?? .sourceUnavailable(reason: error.localizedDescription)
            _ = try? recordingStateMachine.apply(.fail(wrapped))
            activeError = wrapped
            panelController.hideFloatingHUD()
            await openRecordingSetup()
        }
    }

    public func togglePauseResume() {
        switch recordingStateMachine.state {
        case .recording:
            pauseRecording()
        case .paused:
            resumeRecording()
        default:
            break
        }
    }

    public func pauseRecording() {
        guard (try? recordingStateMachine.apply(.pause(at: Date()))) != nil else { return }
        recorder.pauseRecording()
        elapsedDuration = recordingStateMachine.state.elapsedDuration()
    }

    public func resumeRecording() {
        guard (try? recordingStateMachine.apply(.resume(at: Date()))) != nil else { return }
        recorder.resumeRecording()
    }

    public func stopRecording() async {
        guard (try? recordingStateMachine.apply(.stop)) != nil else { return }
        stopLiveTimers()
        isAnnotationModeEnabled = false
        liveAnnotationStrokes.removeAll()
        panelController.hideAnnotationOverlay()

        guard let outputURL = activeTempOutputURL, let cfg = liveRecordingConfiguration else {
            let error = OrynError.recordingFinalizationFailed(reason: "No active recording file.")
            _ = try? recordingStateMachine.apply(.fail(error))
            activeError = error
            panelController.hideFloatingHUD()
            return
        }
        let capturedTitle = activeSessionTitle
        defer {
            liveRecordingConfiguration = nil
            activeTempOutputURL = nil
            recordingBeingReplacedID = nil
            activeSessionTitle = nil
        }

        do {
            let inspection = try await recorder.stopAndFinalize()
            let recordingID = recordingBeingReplacedID ?? UUID()
            let thumbURL = thumbnailsDirectoryURL.appendingPathComponent("\(recordingID.uuidString).jpg")
            try? await recorder.postProcessor.generateThumbnail(for: outputURL, destinationURL: thumbURL)

            let shouldAutoUpload = cfg.destinationProvider == .googleDrive
                && cfg.autoUploadWhenConnected
                && connectedGoogleAccount != nil
                && !isGoogleSessionExpired

            let finalizedRecording: Recording
            if let replaceID = recordingBeingReplacedID,
               var existing = try await recordingRepo?.fetch(id: replaceID) {
                // Remove superseded local file cleanly after new file is verified
                if let oldPath = existing.localFilePath, oldPath != outputURL.path {
                    try? FileManager.default.removeItem(atPath: oldPath)
                }
                existing.localFilePath = outputURL.path
                existing.thumbnailPath = FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL.path : existing.thumbnailPath
                existing.durationSeconds = inspection.durationSeconds
                existing.width = inspection.width
                existing.height = inspection.height
                existing.frameRate = inspection.frameRate
                existing.fileSizeBytes = inspection.fileSizeBytes
                existing.version += 1
                existing.aiInsights = nil
                existing.updatedAt = Date()
                finalizedRecording = existing
            } else {
                finalizedRecording = Recording(
                    id: recordingID,
                    title: capturedTitle ?? formattedRecordingTitle(),
                    durationSeconds: inspection.durationSeconds,
                    width: inspection.width,
                    height: inspection.height,
                    frameRate: inspection.frameRate,
                    fileSizeBytes: inspection.fileSizeBytes,
                    localFilePath: outputURL.path,
                    thumbnailPath: FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL.path : nil,
                    storageProvider: shouldAutoUpload ? .googleDrive : .localOnly,
                    uploadState: .localOnly,
                    sharingVisibility: shouldAutoUpload ? .anyoneWithLink : cfg.defaultSharingVisibility,
                    sharingStatus: .notShared,
                    hasCameraTrack: cfg.camera.isEnabled,
                    hasMicrophoneAudio: cfg.audio.captureMicrophone,
                    hasSystemAudio: cfg.audio.captureSystemAudio
                )
            }

            try await recordingRepo?.upsert(finalizedRecording)
            latestCapture = finalizedRecording
            await refreshLibrary()
            selectedRecordingID = finalizedRecording.id
            showToast("Recording saved locally (\(TimestampFormatter.formatDurationSeconds(inspection.durationSeconds)))")

            if shouldAutoUpload || finalizedRecording.version > 1 && finalizedRecording.hasCloudCopy {
                do {
                    try await uploadCoordinator?.enqueueUpload(recordingID: finalizedRecording.id)
                } catch {
                    activeError = error as? OrynError ?? .uploadInterrupted(bytesUploaded: 0)
                }
            }
            _ = try? recordingStateMachine.apply(.finalizationSucceeded(recordingID: finalizedRecording.id))
            panelController.showFloatingHUD(contentView: NSHostingView(rootView: CaptureDeliveryHUDView(
                coordinator: self, recordingID: finalizedRecording.id
            )))

            if preferences.enableLocalAI {
                Task { await runLocalAIAnalysis(for: finalizedRecording.id) }
            }
        } catch let err as OrynError {
            _ = try? recordingStateMachine.apply(.fail(err))
            activeError = err
            panelController.hideFloatingHUD()
            await openRecordingSetup()
        } catch {
            let wrapped = OrynError.recordingFinalizationFailed(reason: error.localizedDescription)
            _ = try? recordingStateMachine.apply(.fail(wrapped))
            activeError = wrapped
            panelController.hideFloatingHUD()
            await openRecordingSetup()
        }
    }

    public func cancelRecording() async {
        guard !isPreparingRecording, (try? recordingStateMachine.apply(.cancel)) != nil else { return }
        isPreparingRecording = true
        defer { isPreparingRecording = false }
        stopLiveTimers()
        isAnnotationModeEnabled = false
        liveAnnotationStrokes.removeAll()
        panelController.hideFloatingHUD()
        panelController.hideAnnotationOverlay()
        await recorder.cancelAndDiscard()
        activeTempOutputURL = nil
        recordingBeingReplacedID = nil
        liveRecordingConfiguration = nil
        activeSessionTitle = nil
    }

    public func restartRecording() async {
        let replacingID = recordingBeingReplacedID
        await cancelRecording()
        if let replacingID, let rec = recordings.first(where: { $0.id == replacingID }) {
            await startRecordingFlow(replacingRecording: rec)
        } else {
            await startRecordingFlow()
        }
    }

    public func toggleMicrophoneDuringRecording() {
        guard var configuration = liveRecordingConfiguration, configuration.audio.captureMicrophone else { return }
        configuration.audio.isMicrophoneMuted.toggle()
        liveRecordingConfiguration = configuration
        configuration.camera.isEnabled = isLiveCameraOn
        recorder.updateLiveConfiguration(configuration)
    }

    public func selectMicrophoneInput(enabled: Bool, deviceUniqueID: String?) async {
        if enabled {
            let micOK = await permissionManager.ensureMicrophonePermission()
            refreshPermissionsAndDevices()
            guard micOK else {
                preferences.lastRecordingConfig.audio.captureMicrophone = false
                await savePreferences()
                activeError = .microphonePermissionDenied
                return
            }
            if activeError == .microphonePermissionDenied {
                activeError = nil
            }
        }
        preferences.lastRecordingConfig.audio.captureMicrophone = enabled
        preferences.lastRecordingConfig.audio.microphoneDeviceUniqueID = deviceUniqueID
        await savePreferences()
        if recordingStateMachine.state.isActiveSession {
            if var live = liveRecordingConfiguration {
                live.audio.isMicrophoneMuted = !enabled
                live.audio.microphoneDeviceUniqueID = deviceUniqueID
                liveRecordingConfiguration = live
                recorder.updateLiveConfiguration(live)
                if enabled {
                    recorder.audioService.switchMicrophoneDevice(deviceUniqueID: deviceUniqueID)
                }
            }
        } else {
            await syncIdlePreviewSessions()
        }
    }

    public func selectCameraInput(enabled: Bool, deviceUniqueID: String?) async {
        if enabled, !recordingStateMachine.state.isActiveSession {
            let camOK = await permissionManager.ensureCameraPermission()
            refreshPermissionsAndDevices()
            guard camOK else {
                preferences.lastRecordingConfig.camera.isEnabled = false
                await savePreferences()
                activeError = .cameraPermissionDenied
                return
            }
            if activeError == .cameraPermissionDenied {
                activeError = nil
            }
        }
        preferences.lastRecordingConfig.camera.isEnabled = enabled
        preferences.lastRecordingConfig.camera.deviceUniqueID = deviceUniqueID
        await savePreferences()

        if recordingStateMachine.state.isActiveSession {
            guard !isSwitchingLiveCamera, var live = liveRecordingConfiguration else { return }
            isSwitchingLiveCamera = true
            defer { isSwitchingLiveCamera = false }
            if enabled {
                guard await permissionManager.ensureCameraPermission() else {
                    activeError = .cameraPermissionDenied
                    return
                }
                do {
                    try await recorder.cameraService.startCapture(deviceUniqueID: deviceUniqueID)
                    live.camera.isEnabled = true
                    live.camera.deviceUniqueID = deviceUniqueID
                    liveRecordingConfiguration = live
                    liveCameraEnabled = true
                    recorder.updateLiveConfiguration(live)
                } catch {
                    activeError = error as? OrynError ?? .sourceUnavailable(reason: error.localizedDescription)
                }
            } else {
                live.camera.isEnabled = false
                liveRecordingConfiguration = live
                liveCameraEnabled = false
                recorder.updateLiveConfiguration(live)
                recorder.cameraService.stopCapture()
            }
            showFloatingControlsHUD()
        } else {
            await syncIdlePreviewSessions()
            panelController.updateSetupSizeIfNeeded()
        }
    }

    public var isLiveCameraOn: Bool { liveCameraEnabled ?? liveRecordingConfiguration?.camera.isEnabled ?? false }
    private var liveCameraEnabled: Bool?

    public func toggleCameraDuringRecording() async {
        guard !isSwitchingLiveCamera, let outputURL = activeTempOutputURL,
              var configuration = liveRecordingConfiguration else { return }
        let enabled = !isLiveCameraOn
        isSwitchingLiveCamera = true
        defer { isSwitchingLiveCamera = false }
        do {
            if enabled {
                guard await permissionManager.ensureCameraPermission() else {
                    activeError = .cameraPermissionDenied
                    return
                }
                try await recorder.cameraService.startCapture(deviceUniqueID: configuration.camera.deviceUniqueID)
            }
            guard outputURL == activeTempOutputURL, recordingStateMachine.state.isActiveSession,
                  recordingStateMachine.state != .finalizing,
                  let currentConfiguration = liveRecordingConfiguration else { return }
            configuration = currentConfiguration
            configuration.camera.isEnabled = enabled
            liveCameraEnabled = enabled
            liveRecordingConfiguration = configuration
            recorder.updateLiveConfiguration(configuration)
            if !enabled { recorder.cameraService.stopCapture() }
            showFloatingControlsHUD()
        } catch {
            activeError = error as? OrynError ?? .sourceUnavailable(reason: error.localizedDescription)
        }
    }

    public func appendLiveAnnotationStroke(_ stroke: AnnotationStroke) {
        liveAnnotationStrokes.append(stroke)
        recorder.compositor.updateAnnotations(liveAnnotationStrokes)
    }

    public func clearLiveAnnotations() {
        liveAnnotationStrokes.removeAll()
        recorder.compositor.clearAnnotations()
    }

    // MARK: - Rolling Buffer ("Record the Past" — Opt-In Only)

    public func setRollingBufferDuration(_ duration: RollingBufferDuration) async {
        preferences.rollingBufferDuration = duration
        await savePreferences()
        if duration == .disabled {
            await rollingBuffer.stopBuffering()
            isRollingBufferActive = false
            return
        }
        do {
            let granted = await permissionManager.ensureScreenRecordingPermission(promptIfNeeded: true)
            guard granted else {
                preferences.rollingBufferDuration = .disabled
                activeError = .screenRecordingPermissionDenied
                return
            }
            try await rollingBuffer.startOptInBuffering(duration: duration)
            isRollingBufferActive = rollingBuffer.isBufferingActive
        } catch let err as OrynError {
            preferences.rollingBufferDuration = .disabled
            isRollingBufferActive = false
            activeError = err
        } catch {
            preferences.rollingBufferDuration = .disabled
            isRollingBufferActive = false
        }
    }

    public func savePastBufferClip() async {
        let clipID = UUID()
        let outURL = recordingsDirectoryURL.appendingPathComponent("oryn-clip-\(clipID.uuidString).mp4")
        do {
            try await rollingBuffer.exportRecentClip(to: outURL)
            let inspection = try await recorder.postProcessor.inspectVideo(at: outURL)
            let thumbURL = thumbnailsDirectoryURL.appendingPathComponent("\(clipID.uuidString).jpg")
            try? await recorder.postProcessor.generateThumbnail(for: outURL, destinationURL: thumbURL)
            let rec = Recording(
                id: clipID,
                title: "Instant Replay — \(formattedTimestampNow())",
                durationSeconds: inspection.durationSeconds,
                width: inspection.width,
                height: inspection.height,
                frameRate: inspection.frameRate,
                fileSizeBytes: inspection.fileSizeBytes,
                localFilePath: outURL.path,
                thumbnailPath: FileManager.default.fileExists(atPath: thumbURL.path) ? thumbURL.path : nil
            )
            try await recordingRepo?.upsert(rec)
            await refreshLibrary()
            selectedRecordingID = rec.id
            showToast("Saved \(Int(inspection.durationSeconds))s buffered clip")
        } catch let err as OrynError {
            activeError = err
        } catch {
            activeError = .recordingFinalizationFailed(reason: error.localizedDescription)
        }
    }

    // MARK: - Library, Trimming & Cloud Storage Operations

    public func refreshLibrary() async {
        guard let repo = recordingRepo else { return }
        if let list = try? await repo.searchAndFilter(query: searchQuery, filter: filterScope, sort: sortOrder) {
            self.recordings = list
        }
        if let all = try? await repo.fetchAll() {
            latestSharedRecording = all.first {
                $0.brandedShareURL != nil && !$0.uploadState.isPendingOrActive
                    && [.active, .privateLinkCreated, .processingOnProvider].contains($0.sharingStatus)
            }
            if let capture = latestCapture {
                latestCapture = all.first { $0.id == capture.id }
            }
        }
        if let coord = uploadCoordinator {
            self.isOnline = await coord.currentNetworkStatus()
        }
    }

    public func renameRecording(_ recording: Recording, newTitle: String) async {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = recording
        updated.title = trimmed
        try? await recordingRepo?.upsert(updated)
        if let backendID = updated.backendRecordingID {
            try? await sharingClient.updateRecordingTitle(backendRecordingID: backendID, title: trimmed)
        }
        await refreshLibrary()
    }

    public func trimRecording(
        _ recording: Recording,
        startSeconds: Double,
        endSeconds: Double,
        replaceInPlace: Bool
    ) async {
        guard let localPath = recording.localFilePath else { return }
        let srcURL = URL(fileURLWithPath: localPath)
        let trimmedID = replaceInPlace ? recording.id : UUID()
        let destURL = recordingsDirectoryURL.appendingPathComponent("oryn-trim-\(UUID().uuidString).mp4")

        do {
            let info = try await recorder.postProcessor.trimVideo(
                sourceURL: srcURL,
                startSeconds: startSeconds,
                endSeconds: endSeconds,
                destinationURL: destURL
            )
            let thumbURL = thumbnailsDirectoryURL.appendingPathComponent("\(trimmedID.uuidString).jpg")
            try? await recorder.postProcessor.generateThumbnail(for: destURL, destinationURL: thumbURL)

            if replaceInPlace {
                var updated = recording
                try? FileManager.default.removeItem(at: srcURL)
                updated.localFilePath = destURL.path
                updated.durationSeconds = info.durationSeconds
                updated.fileSizeBytes = info.fileSizeBytes
                updated.version += 1
                updated.aiInsights = nil
                updated.thumbnailPath = thumbURL.path
                try await recordingRepo?.upsert(updated)
                if updated.hasCloudCopy {
                    try? await uploadCoordinator?.enqueueUpload(recordingID: updated.id)
                }
                showToast("Trimmed & bumped to v\(updated.version)")
            } else {
                let copyRec = Recording(
                    id: trimmedID,
                    title: "\(recording.title) (Trimmed)",
                    durationSeconds: info.durationSeconds,
                    width: info.width,
                    height: info.height,
                    frameRate: info.frameRate,
                    fileSizeBytes: info.fileSizeBytes,
                    localFilePath: destURL.path,
                    thumbnailPath: thumbURL.path
                )
                try await recordingRepo?.upsert(copyRec)
                selectedRecordingID = copyRec.id
                showToast("Saved trimmed recording")
            }
            await refreshLibrary()
        } catch let err as OrynError {
            activeError = err
        } catch {
            activeError = .trimFailed(reason: error.localizedDescription)
        }
    }

    public func connectGoogleDrive() async {
        guard !isConnectingDrive else { return }
        isConnectingDrive = true
        defer { isConnectingDrive = false }
        activeError = nil
        await savePreferences()
        do {
            let profile = try await googleDriveProvider.authenticate()
            let (folderID, folderName) = try await googleDriveProvider.ensureDestinationFolder(
                preferredFolderID: preferences.dedicatedGoogleFolderID,
                preferredName: preferences.dedicatedGoogleFolderName
            )
            preferences.dedicatedGoogleFolderID = folderID
            preferences.dedicatedGoogleFolderName = folderName
            preferences.lastRecordingConfig.destinationProvider = .googleDrive
            preferences.lastRecordingConfig.autoUploadWhenConnected = true
            preferences.lastRecordingConfig.defaultSharingVisibility = .anyoneWithLink
            preferences.automaticSharingAfterConsent = true
            await savePreferences()

            var enriched = profile
            enriched.dedicatedFolderID = folderID
            enriched.dedicatedFolderName = folderName
            try? await googleAuthService.saveUpdatedAccountProfile(enriched)
            self.connectedGoogleAccount = enriched
            self.isGoogleSessionExpired = false
            self.storageQuota = try? await googleDriveProvider.fetchStorageQuota()
            await uploadCoordinator?.resumeAuthenticationBlockedJobs()
            showToast("Connected Google Drive (\(profile.email))")
        } catch let err as OrynError {
            if err == .oauthTestingTokenExpired || err == .credentialsExpired || err == .credentialsRevoked {
                self.isGoogleSessionExpired = true
            }
            if err != .authenticationCancelled {
                activeError = err
            }
        } catch {
            activeError = .authenticationFailed(reason: error.localizedDescription)
        }
    }

    public func disconnectGoogleDrive() async {
        // Explicitly never deletes user's Google Drive files (Section 11 & 12.1)
        try? await googleDriveProvider.disconnect()
        connectedGoogleAccount = nil
        isGoogleSessionExpired = false
        storageQuota = nil
        preferences.lastRecordingConfig.destinationProvider = .localOnly
        await savePreferences()
        showToast("Disconnected Google Drive. Your cloud files remain untouched.")
    }

    public func uploadOrRetryRecording(_ recording: Recording) async {
        guard connectedGoogleAccount != nil else {
            activeError = .credentialsExpired
            return
        }
        do {
            try await uploadCoordinator?.enqueueUpload(recordingID: recording.id)
        } catch let err as OrynError {
            activeError = err
        } catch {
            activeError = .uploadInterrupted(bytesUploaded: 0)
        }
    }

    public func cancelUpload(_ recording: Recording) async {
        await uploadCoordinator?.cancelUpload(recordingID: recording.id)
    }

    public func updateSharingMode(_ recording: Recording, visibility: SharingVisibility, rotateLink: Bool = false) async {
        var updated = recording
        updated.sharingVisibility = visibility
        try? await recordingRepo?.upsert(updated)

        guard let fileID = updated.providerFileID else {
            await uploadOrRetryRecording(updated)
            return
        }

        do {
            let verifiedMeta = try await googleDriveProvider.applySharingPermissions(
                fileID: fileID,
                visibility: visibility,
                allowedEmails: []
            )
            let playbackDesc = googleDriveProvider.resolvePlaybackDescriptor(fileMetadata: verifiedMeta)
            let published = try await sharingClient.publishOrUpdateShare(
                recording: updated,
                playbackDescriptor: playbackDesc,
                rotatePublicID: rotateLink
            )
            updated.backendRecordingID = published.backendRecordingID
            updated.publicShareID = published.publicID
            updated.brandedShareURL = published.brandedURL
            updated.sharingStatus = visibility == .privateAccess ? .privateLinkCreated : .active
            updated.uploadState = .shared(publicShareID: published.publicID, shareURL: published.brandedURL)
            try await recordingRepo?.upsert(updated)
            await refreshLibrary()
            showToast(rotateLink ? "Rotated branded share URL" : "Updated sharing permissions")
        } catch let err as OrynError {
            activeError = err
        } catch {
            activeError = .remotePermissionChangeFailed(reason: error.localizedDescription)
        }
    }

    public func revokeSharing(_ recording: Recording) async {
        var updated = recording
        if let fileID = updated.providerFileID {
            try? await googleDriveProvider.revokeSharing(fileID: fileID)
        }
        if let pubID = updated.publicShareID {
            try? await sharingClient.disableShareLink(publicID: pubID)
        }
        updated.sharingVisibility = .privateAccess
        updated.sharingStatus = .revoked
        if let fileID = updated.providerFileID {
            updated.uploadState = .uploaded(providerFileID: fileID)
        }
        try? await recordingRepo?.upsert(updated)
        await refreshLibrary()
        showToast("Sharing revoked on Google Drive & branded link disabled")
    }

    public func deleteLocalCopyOnly(_ recording: Recording) async {
        if let path = recording.localFilePath {
            try? FileManager.default.removeItem(atPath: path)
        }
        if recording.hasCloudCopy {
            var updated = recording
            updated.localFilePath = nil
            try? await recordingRepo?.upsert(updated)
        } else {
            if let thumb = recording.thumbnailPath {
                try? FileManager.default.removeItem(atPath: thumb)
            }
            try? await recordingRepo?.deleteRecord(id: recording.id)
        }
        await refreshLibrary()
    }

    public func deleteCloudFileConfirmed(_ recording: Recording) async {
        if let fileID = recording.providerFileID {
            do {
                try await googleDriveProvider.deleteRemoteRecording(fileID: fileID)
            } catch let err as OrynError {
                activeError = err
                return
            } catch {
                activeError = .backendUnavailable(reason: error.localizedDescription)
                return
            }
        }
        if let backendID = recording.backendRecordingID {
            try? await sharingClient.markRemoteRecordingDeleted(backendRecordingID: backendID)
        }

        if recording.hasLocalCopy {
            var updated = recording
            updated.providerFileID = nil
            updated.providerWebViewURL = nil
            updated.publicShareID = nil
            updated.brandedShareURL = nil
            updated.sharingStatus = .notShared
            updated.storageProvider = .localOnly
            updated.uploadState = .localOnly
            try? await recordingRepo?.upsert(updated)
        } else {
            try? await recordingRepo?.deleteRecord(id: recording.id)
        }
        await refreshLibrary()
        showToast("Deleted cloud file from Google Drive")
    }

    public func exportRecordingLocally(_ recording: Recording) {
        guard let localPath = recording.localFilePath, FileManager.default.fileExists(atPath: localPath) else { return }
        let savePanel = NSSavePanel()
        savePanel.nameFieldStringValue = "\(recording.title).mp4"
        savePanel.allowedContentTypes = [.mpeg4Movie]
        if savePanel.runModal() == .OK, let dest = savePanel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: URL(fileURLWithPath: localPath), to: dest)
            showToast("Exported MP4 to \(dest.lastPathComponent)")
        }
    }

    public func copyShareLink(for recording: Recording) {
        guard let url = recording.brandedShareURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        showToast("Copied branded link to clipboard")
    }

    public func createAndCopyAILink(for recordingID: UUID) async {
        guard !isPreparingAILink else { return }
        isPreparingAILink = true
        defer { isPreparingAILink = false }

        do {
            guard let recordingRepo,
                  let recording = try await recordingRepo.fetch(id: recordingID),
                  let publicID = recording.publicShareID,
                  recording.sharingVisibility == .anyoneWithLink,
                  recording.hasLocalCopy, let localPath = recording.localFilePath else {
                throw OrynError.validationFailed(
                    field: "AI Link", reason: "Keep a Mac copy and share the recording with Anyone with the Link first."
                )
            }
            let videoURL = URL(fileURLWithPath: localPath)
            let frames = try await recorder.postProcessor.sampleFramesForAI(from: videoURL)
            // Earlier versions of Oryn could retain insights from the video before a trim or replacement.
            let cachedSegments = recording.version == 1 ? recording.aiInsights?.segments : nil
            var segments = cachedSegments ?? []
            if cachedSegments == nil, await permissionManager.ensureSpeechRecognitionPermission() {
                segments = (try? await aiService.transcribeRecording(
                    videoURL: videoURL, preferredLocaleIdentifier: preferences.preferredTranscriptionLocale
                )) ?? []
            }
            try Task.checkCancellation()
            guard let current = try await recordingRepo.fetch(id: recordingID),
                  current.version == recording.version, current.publicShareID == publicID,
                  current.sharingVisibility == .anyoneWithLink else {
                throw OrynError.linkPublicationFailed(reason: "The recording or its sharing settings changed. Try again.")
            }
            let link = try await sharingClient.publishAIContext(
                publicID: publicID,
                version: recording.version,
                frames: frames,
                segments: segments,
                durationSeconds: recording.durationSeconds
            )
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(link, forType: .string)
            showToast(segments.isEmpty ? "Copied AI link with screenshots. Transcript unavailable." : "Copied AI link")
        } catch let error as OrynError {
            activeError = error
        } catch {
            activeError = .linkPublicationFailed(reason: error.localizedDescription)
        }
    }

    public func disableAILink(for recording: Recording) async {
        guard !isPreparingAILink, let publicID = recording.publicShareID else { return }
        isPreparingAILink = true
        defer { isPreparingAILink = false }
        do {
            try await sharingClient.disableAIContext(publicID: publicID)
            showToast("AI link disabled")
        } catch let error as OrynError {
            activeError = error
        } catch {
            activeError = .linkPublicationFailed(reason: error.localizedDescription)
        }
    }

    public func copyLatestShareLink() {
        if let latest = latestSharedRecording {
            copyShareLink(for: latest)
        }
    }

    // MARK: - Collaboration Sync & Local AI

    public func loadCollaborationItems(for recording: Recording) async {
        guard let publicID = recording.publicShareID else {
            activeComments = []
            activeQuestions = []
            activeTasks = []
            return
        }
        activeComments = (try? await sharingClient.fetchComments(publicID: publicID)) ?? []
        activeQuestions = (try? await sharingClient.fetchQuestions(publicID: publicID)) ?? []
        activeTasks = (try? await sharingClient.fetchTasks(publicID: publicID)) ?? []
    }

    public func postOwnerComment(for recording: Recording, body: String, timestampMs: Int64?) async {
        guard let pubID = recording.publicShareID, !body.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        do {
            _ = try await sharingClient.postComment(
                publicID: pubID,
                body: body,
                authorName: connectedGoogleAccount?.displayName ?? "Owner",
                timestampMs: timestampMs,
                isManualTimestamp: true,
                spatialAnchor: nil,
                parentCommentID: nil,
                recordingVersion: recording.version
            )
            await loadCollaborationItems(for: recording)
        } catch let err as OrynError {
            activeError = err
        } catch {}
    }

    public func createOwnerQuestion(
        for recording: Recording,
        kind: InteractiveQuestionKind,
        title: String,
        options: [String],
        timestampMs: Int64?
    ) async {
        guard let pubID = recording.publicShareID, !title.isEmpty else { return }
        _ = try? await sharingClient.createQuestion(
            publicID: pubID,
            kind: kind,
            title: title,
            details: "",
            timestampMs: timestampMs,
            options: options,
            isRequired: false
        )
        await loadCollaborationItems(for: recording)
    }

    public func createOwnerTask(
        for recording: Recording,
        title: String,
        priority: TaskPriority,
        timestampMs: Int64?,
        relatedCommentID: String? = nil
    ) async {
        guard let pubID = recording.publicShareID, !title.isEmpty else { return }
        _ = try? await sharingClient.createTask(
            publicID: pubID,
            title: title,
            details: "",
            priority: priority,
            assignee: nil,
            timestampMs: timestampMs,
            relatedCommentID: relatedCommentID
        )
        await loadCollaborationItems(for: recording)
    }

    public func toggleTaskCompletion(_ task: ActionTaskItem, for recording: Recording) async {
        let next: TaskStatus = task.status == .completed ? .open : .completed
        try? await sharingClient.updateTaskStatus(taskID: task.id, status: next)
        await loadCollaborationItems(for: recording)
    }

    public func runLocalAIAnalysis(for recordingID: UUID) async {
        guard var recording = try? await recordingRepo?.fetch(id: recordingID),
              let localPath = recording.localFilePath else {
            return
        }
        let granted = await permissionManager.ensureSpeechRecognitionPermission()
        guard granted else {
            activeError = .speechRecognitionPermissionDenied
            return
        }

        isAnalyzingAI = true
        defer { isAnalyzingAI = false }

        do {
            let insights = try await aiService.analyzeRecording(
                videoURL: URL(fileURLWithPath: localPath),
                preferredLocaleIdentifier: preferences.preferredTranscriptionLocale
            )
            recording.aiInsights = insights
            try await recordingRepo?.upsert(recording)
            await refreshLibrary()
            showToast("Generated on-device transcript & chapters")
        } catch let err as OrynError {
            activeError = err
        } catch {
            activeError = .localAIUnavailable(reason: error.localizedDescription)
        }
    }

    public func performRecovery(_ action: RecoveryAction) {
        switch action {
        case .openScreenRecordingSettings, .openMicrophoneSettings, .openCameraSettings, .openSpeechRecognitionSettings:
            permissionManager.openSystemSettings(for: action)
        case .selectAnotherSource:
            Task { await loadQuickCaptureSources(requestPermission: true) }
        case .freeUpDiskSpace:
            NSWorkspace.shared.open(recordingsDirectoryURL)
        case .reconnectStorageAccount:
            Task { await connectGoogleDrive() }
        case .retryUpload:
            if let rec = latestCapture ?? selectedRecording {
                Task { await uploadOrRetryRecording(rec) }
            }
        case .configureOAuthClientID, .openStorageSettings:
            selectedSettingsTab = "storage"
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        case .checkNetworkConnection, .none:
            break
        }
        activeError = nil
    }

    // MARK: - Private Helpers

    private func startLiveTimers() {
        meterAndTimerTask?.cancel()
        meterAndTimerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.elapsedDuration = self.recordingStateMachine.state.elapsedDuration()
                self.liveMicrophoneLevel = self.recorder.audioService.currentAudioLevel()
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func stopLiveTimers() {
        meterAndTimerTask?.cancel()
        meterAndTimerTask = nil
        elapsedDuration = 0
        liveMicrophoneLevel = 0
    }

    private func showFloatingControlsHUD() {
        let hudHost = DraggableHostingView(rootView: FloatingRecordingHUDView(coordinator: self))
        panelController.showFloatingHUD(contentView: hudHost)
    }

    private func updateAnnotationOverlayVisibility() {
        guard recordingStateMachine.state.isActiveSession else {
            panelController.hideAnnotationOverlay()
            return
        }
        if isAnnotationModeEnabled, let screen = NSScreen.main {
            let canvasHost = NSHostingView(rootView: LiveAnnotationCanvasView(coordinator: self))
            canvasHost.frame = screen.frame
            panelController.showAnnotationOverlay(on: screen.frame, interactive: true, contentView: canvasHost)
        } else {
            panelController.hideAnnotationOverlay()
        }
    }

    public var nextRecordingSequenceNumber: Int {
        var highest = recordings.count
        for rec in recordings {
            let trimmed = rec.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("record ") {
                let numPart = trimmed.dropFirst("record ".count).trimmingCharacters(in: .whitespaces)
                if let n = Int(numPart), n > highest {
                    highest = n
                }
            }
        }
        return highest + 1
    }

    public var plannedRecordingTitle: String {
        formattedRecordingTitle()
    }

    public func formattedRecordingTitle() -> String {
        let now = Date()
        let dateFmt = DateFormatter()
        dateFmt.dateStyle = .medium
        dateFmt.timeStyle = .none
        let timeFmt = DateFormatter()
        timeFmt.dateStyle = .none
        timeFmt.timeStyle = .short
        let seq = nextRecordingSequenceNumber
        let format = preferences.defaultTitleFormat.trimmingCharacters(in: .whitespacesAndNewlines)
        if format.isEmpty {
            return "Record \(seq)"
        }
        return format
            .replacingOccurrences(of: "{n}", with: "\(seq)")
            .replacingOccurrences(of: "{date}", with: dateFmt.string(from: now))
            .replacingOccurrences(of: "{time}", with: timeFmt.string(from: now))
    }

    private func formattedTimestampNow() -> String {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        return fmt.string(from: Date())
    }

    public func showToast(_ message: String) {
        statusToastMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self?.statusToastMessage == message {
                self?.statusToastMessage = nil
            }
        }
    }

    // MARK: - App Distribution & OTA Self-Updates

    private func startPeriodicUpdateChecks() {
        periodicUpdateCheckTask?.cancel()
        periodicUpdateCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                if !self.recordingStateMachine.state.isActiveSession {
                    await self.checkForUpdates(userInitiated: false)
                }
                // Re-check every 6 hours
                try? await Task.sleep(nanoseconds: 6 * 3_600 * 1_000_000_000)
            }
        }
    }

    public func checkForUpdates(userInitiated: Bool = false) async {
        if case .downloading = updateStatus { return }
        if case .installing = updateStatus { return }

        if userInitiated {
            updateStatus = .checking
        }

        let baseURL = URL(string: preferences.apiBaseURLString) ?? identity.defaultAPIBaseURL
        do {
            if let manifest = try await updateService.checkForUpdates(
                apiBaseURL: baseURL,
                fallbackBaseURL: identity.defaultAPIBaseURL,
                publicKeyBase64: identity.releaseSigningPublicKeyBase64
            ) {
                let wasAlreadyNotified = (updateStatus.availableManifest?.version == manifest.version
                    && updateStatus.availableManifest?.buildNumber == manifest.buildNumber)
                updateStatus = .updateAvailable(manifest)
                panelController.updateSetupSizeIfNeeded()
                if userInitiated {
                    showToast("Update v\(manifest.version) is ready to install!")
                } else if !wasAlreadyNotified {
                    notificationService.postNotification(
                        title: "\(identity.productName) \(manifest.version) Available",
                        body: manifest.releaseNotes.isEmpty ? "Open Oryn to install the latest update." : manifest.releaseNotes
                    )
                }
            } else {
                let ver = AppUpdateService.currentVersionString
                let build = AppUpdateService.currentBuildNumber
                updateStatus = .upToDate(currentVersion: ver, currentBuild: build)
                panelController.updateSetupSizeIfNeeded()
                if userInitiated {
                    showToast("\(identity.productName) v\(ver) is up to date")
                }
            }
        } catch {
            if userInitiated {
                let msg = error.localizedDescription
                updateStatus = .failed(message: msg)
                showToast("Update check failed: \(msg)")
            }
        }
    }

    public func installAvailableUpdate() async {
        guard let manifest = updateStatus.availableManifest else { return }
        guard !recordingStateMachine.state.isActiveSession else {
            showToast("Finish your active recording before installing the update.")
            return
        }

        updateStatus = .downloading(manifest: manifest, progress: 0.02)
        panelController.updateSetupSizeIfNeeded()

        do {
            try await updateService.downloadAndInstall(
                manifest: manifest,
                publicKeyBase64: identity.releaseSigningPublicKeyBase64
            ) { [weak self] fraction in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if fraction >= 0.96 {
                        self.updateStatus = .installing(manifest: manifest)
                    } else {
                        self.updateStatus = .downloading(manifest: manifest, progress: fraction)
                    }
                }
            }
        } catch {
            let msg = error.localizedDescription
            updateStatus = .failed(message: msg)
            panelController.updateSetupSizeIfNeeded()
            showToast("Update failed: \(msg)")
        }
    }

    public func copyAppDownloadLink() {
        let base = URL(string: preferences.shareBaseURLString) ?? identity.defaultShareBaseURL
        let downloadURL = base.appendingPathComponent("download").absoluteString
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(downloadURL, forType: .string)
        showToast("Copied Oryn download link to clipboard")
    }
}
