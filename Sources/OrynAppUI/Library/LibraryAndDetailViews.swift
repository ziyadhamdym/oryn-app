import AppKit
import AVKit
import Combine
import SwiftUI
#if canImport(OrynDomain)
import OrynDomain
#endif

public struct MainWorkspaceView: View {
    @Bindable public var coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        NavigationSplitView {
            sidebarView
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } content: {
            recordingListColumn
                .navigationSplitViewColumnWidth(min: 290, ideal: 340)
        } detail: {
            if let selected = coordinator.selectedRecording {
                RecordingDetailView(coordinator: coordinator, recording: selected)
                    .id(selected.id)
            } else {
                ContentUnavailableView(
                    "No Recording Selected",
                    systemImage: "video.badge.plus",
                    description: Text("Start a recording or pick a video from your library.")
                )
            }
        }
        .sheet(isPresented: $coordinator.isShowingConfigSheet) {
            RecordingConfigPanelView(coordinator: coordinator)
        }
        .overlay(alignment: .bottom) {
            VStack(spacing: OrynTokens.spaceSM) {
                if let manifest = coordinator.updateStatus.availableManifest {
                    HStack(spacing: OrynTokens.spaceMD) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(OrynTokens.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Oryn v\(manifest.version) is available")
                                .font(.subheadline.weight(.semibold))
                            if case .downloading(_, let progress) = coordinator.updateStatus {
                                Text("Downloading update… \(Int((progress * 100).rounded()))%")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if case .installing = coordinator.updateStatus {
                                Text("Installing and restarting Oryn…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if !manifest.releaseNotes.isEmpty {
                                Text(manifest.releaseNotes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        if case .updateAvailable = coordinator.updateStatus {
                            Button("Update & Restart") {
                                Task { await coordinator.installAvailableUpdate() }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .padding(.horizontal, OrynTokens.spaceLG)
                    .padding(.vertical, OrynTokens.spaceMD)
                    .frame(maxWidth: 640)
                    .orynFloatingSurface(cornerRadius: OrynTokens.radiusLG)
                }
                if let error = coordinator.activeError {
                    ErrorRecoveryBannerView(
                        error: error,
                        onRecover: { coordinator.performRecovery($0) },
                        onDismiss: { coordinator.activeError = nil }
                    )
                    .frame(maxWidth: 680)
                    .padding(.horizontal, OrynTokens.spaceLG)
                }
                if let toast = coordinator.statusToastMessage {
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, OrynTokens.spaceLG)
                        .padding(.vertical, OrynTokens.spaceSM)
                        .orynFloatingSurface(cornerRadius: OrynTokens.radiusPill)
                }
            }
            .padding(.bottom, OrynTokens.spaceLG)
        }
    }

    private var sidebarView: some View {
        List(selection: $coordinator.filterScope) {
            Section("Library") {
                ForEach(RecordingFilterScope.allCases) { scope in
                    Label(scope.displayName, systemImage: iconForScope(scope))
                        .tag(scope)
                }
            }

            Section("Storage Status") {
                if let account = coordinator.connectedGoogleAccount {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Google Drive", systemImage: "externaldrive.fill.badge.checkmark")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(OrynTokens.successGreen)
                        Text(account.email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if let folder = account.dedicatedFolderName {
                            Text("Folder: \(folder)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("Offline / Local Mode", systemImage: "internaldrive")
                            .font(.subheadline.weight(.medium))
                        Text("Recordings stay on this Mac until you connect Google Drive.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await coordinator.openRecordingSetup() }
                } label: {
                    Label("New Recording", systemImage: "record.circle.fill")
                }
                .tint(OrynTokens.recordingRed)
                .help("Start a new screen recording (\(coordinator.preferences.shortcutStartStop))")
            }
            ToolbarItem {
                Button("Advanced Capture", systemImage: "slider.horizontal.3") {
                    coordinator.isShowingConfigSheet = true
                }
                .disabled(coordinator.recordingStateMachine.state.isActiveSession || coordinator.isPreparingRecording)
            }
            ToolbarItem {
                SettingsLink {
                    Label("Shortcuts (\(coordinator.preferences.shortcutStartStop))", systemImage: "command")
                }
                .simultaneousGesture(TapGesture().onEnded {
                    coordinator.selectedSettingsTab = "shortcuts"
                })
                .help("Customize Keyboard Shortcuts (\(coordinator.preferences.shortcutStartStop))")
            }
        }
    }

    private var recordingListColumn: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Sort", selection: $coordinator.sortOrder) {
                    ForEach(RecordingSortOrder.allCases) { order in
                        Text(order.displayName).tag(order)
                    }
                }
                .labelsHidden()
                Spacer()
                Text("\(coordinator.recordings.count) items")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, OrynTokens.spaceMD)
            .padding(.vertical, OrynTokens.spaceSM)

            Divider()

            if coordinator.recordings.isEmpty {
                ContentUnavailableView(
                    "Your Library Is Empty",
                    systemImage: "sparkles.tv",
                    description: Text("Click New Recording or press \(coordinator.preferences.shortcutStartStop) to record your screen, camera, and audio.")
                )
            } else {
                List(coordinator.recordings, selection: $coordinator.selectedRecordingID) { rec in
                    RecordingRowView(
                        recording: rec,
                        progress: coordinator.uploadProgressByID[rec.id]
                    )
                    .tag(rec.id)
                }
            }
        }
        .searchable(text: $coordinator.searchQuery, prompt: "Search titles, summaries & transcripts")
    }

    private func iconForScope(_ scope: RecordingFilterScope) -> String {
        switch scope {
        case .all: return "film.stack"
        case .sharedOnly: return "link"
        case .cloudUploaded: return "icloud.and.arrow.up"
        case .localOnly: return "laptopcomputer"
        case .pendingUploads: return "arrow.triangle.2.circlepath"
        case .attentionNeeded: return "exclamationmark.circle"
        }
    }
}

public struct RecordingRowView: View {
    public let recording: Recording
    public let progress: UploadProgressSnapshot?

    public var body: some View {
        HStack(spacing: OrynTokens.spaceMD) {
            ZStack {
                RoundedRectangle(cornerRadius: OrynTokens.radiusSM)
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 84, height: 50)
                if let thumbPath = recording.thumbnailPath,
                   let nsImage = NSImage(contentsOfFile: thumbPath) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 84, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: OrynTokens.radiusSM))
                } else {
                    Image(systemName: "play.rectangle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(recording.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(TimestampFormatter.formatDurationSeconds(recording.durationSeconds))
                        .font(.caption.monospacedDigit())
                    Text("•")
                    Text(ByteCountFormatter.string(fromByteCount: recording.fileSizeBytes, countStyle: .file))
                        .font(.caption)
                    if recording.version > 1 {
                        Text("v\(recording.version)")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 5)
                            .background(OrynTokens.accent.opacity(0.15), in: Capsule())
                    }
                }
                .foregroundStyle(.secondary)

                if let progress {
                    ProgressView(value: progress.fractionCompleted)
                        .controlSize(.small)
                } else {
                    Text(recording.uploadState.kindTag)
                        .font(.caption2)
                        .foregroundStyle(recording.sharingStatus == .active ? OrynTokens.successGreen : .secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

public struct RecordingDetailView: View {
    @Bindable public var coordinator: AppCoordinator
    public let recording: Recording

    @State private var player: AVPlayer?
    @State private var isPlaying: Bool = false
    @State private var isEditingTitle: Bool = false
    @State private var editableTitle: String = ""
    @State private var trimStart: Double = 0
    @State private var trimEnd: Double = 1
    @State private var sidebarTab: Int = 0
    @State private var isSidebarVisible: Bool = true
    @State private var confirmCloudDelete: Bool = false
    @State private var confirmAILink = false

    @State private var askInputText: String = ""
    @State private var askAnswerText: String?
    @State private var isAskingAI: Bool = false
    @State private var selectedReaction: String?
    @FocusState private var isCommentFieldFocused: Bool

    @State private var newCommentText: String = ""
    @State private var newCommentTimestampStr: String = ""
    @State private var newQuestionTitle: String = ""
    @State private var newQuestionKind: InteractiveQuestionKind = .approvalRequest
    @State private var newQuestionOptionsCSV: String = "Approve, Request Changes"
    @State private var newTaskTitle: String = ""
    @State private var newTaskPriority: TaskPriority = .medium

    public init(coordinator: AppCoordinator, recording: Recording) {
        self.coordinator = coordinator
        self.recording = recording
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Left Main Video Stage + Bottom Action Bar
            VStack(spacing: OrynTokens.spaceLG) {
                videoPlayerCard
                bottomActionBar
                if let askAnswerText {
                    askAnswerBanner(askAnswerText)
                }
                Spacer(minLength: 0)
            }
            .padding(OrynTokens.spaceXL)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(nsColor: .windowBackgroundColor))

            if isSidebarVisible {
                Divider()

                rightInspectorSidebar
                    .frame(width: 340)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.45))
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isSidebarVisible {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSidebarVisible = true
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 14, weight: .medium))
                        .padding(8)
                        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .padding(16)
                .help("Show Inspector Sidebar")
            }
        }
        .confirmationDialog(
            "Permanently delete this video from your Google Drive?",
            isPresented: $confirmCloudDelete,
            titleVisibility: .visible
        ) {
            Button("Delete Cloud File from Google Drive", role: .destructive) {
                Task { await coordinator.deleteCloudFileConfirmed(recording) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the MP4 from your Google Drive and disables its branded sharing link. Your local Mac copy (if present) will NOT be deleted.")
        }
        .task {
            editableTitle = recording.title
            trimStart = 0
            trimEnd = max(0.5, recording.durationSeconds)
            if let path = recording.localFilePath, FileManager.default.fileExists(atPath: path) {
                player = AVPlayer(url: URL(fileURLWithPath: path))
            }
            await coordinator.loadCollaborationItems(for: recording)
        }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            guard let player else { return }
            let playingNow = player.timeControlStatus == .playing
            if playingNow != isPlaying {
                isPlaying = playingNow
            }
        }
    }

    // MARK: - Video Player Card (Rounded with Centered Play & Bottom-Left Title Overlay)

    private var videoPlayerCard: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player)
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.black)
            } else {
                RoundedRectangle(cornerRadius: OrynTokens.radiusLG, style: .continuous)
                    .fill(Color.black.opacity(0.9))
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "icloud.and.arrow.down")
                                .font(.system(size: 34))
                                .foregroundStyle(.white.opacity(0.8))
                            Text("Local copy removed. Video remains safely stored in your Google Drive.")
                                .font(.callout)
                                .foregroundStyle(.white.opacity(0.75))
                            if let driveWeb = recording.providerWebViewURL, let url = URL(string: driveWeb) {
                                Button("Open in Google Drive") { NSWorkspace.shared.open(url) }
                                    .buttonStyle(.borderedProminent)
                            }
                        }
                    }
            }

            // Bottom gradient scrim + Title & Duration/Date overlay when paused
            if !isPlaying {
                LinearGradient(
                    colors: [.clear, .clear, .black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                // Centered translucent Play button
                if player != nil {
                    Button {
                        togglePlayback()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(.black.opacity(0.55))
                                .frame(width: 62, height: 62)
                                .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 1))
                            Image(systemName: "play.fill")
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: 2)
                        }
                    }
                    .buttonStyle(.plain)
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 4)
                }

                // Bottom-left Title & Metadata
                VStack {
                    Spacer()
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 5) {
                            if isEditingTitle {
                                TextField("Recording Title", text: $editableTitle)
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundStyle(.white)
                                    .textFieldStyle(.plain)
                                    .onSubmit {
                                        isEditingTitle = false
                                        Task { await coordinator.renameRecording(recording, newTitle: editableTitle) }
                                    }
                            } else {
                                Text(editableTitle.isEmpty ? recording.title : editableTitle)
                                    .font(.system(size: 24, weight: .bold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .onTapGesture {
                                        isEditingTitle = true
                                    }
                                    .help("Click to rename recording")
                            }

                            HStack(spacing: 6) {
                                Image(systemName: "clock")
                                    .font(.system(size: 12, weight: .medium))
                                Text("\(formattedDurationCompact) / \(formattedCreatedDate)")
                                    .font(.system(size: 13, weight: .medium))
                            }
                            .foregroundStyle(.white.opacity(0.82))
                        }

                        Spacer()

                        if let shareURL = recording.brandedShareURL {
                            Button {
                                coordinator.copyShareLink(for: recording)
                            } label: {
                                Label("Copy Link", systemImage: "link")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.black.opacity(0.55), in: Capsule())
                                    .overlay(Capsule().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .help(shareURL)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 20)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 16, y: 6)
    }

    // MARK: - Bottom Action Bar ("Ask anything about the video..." + Reactions + Comment)

    private var bottomActionBar: some View {
        HStack(spacing: OrynTokens.spaceMD) {
            // Ask anything about the video...
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)

                TextField("Ask anything about the video...", text: $askInputText)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .onSubmit {
                        Task { await submitAskQuestion() }
                    }

                if isAskingAI {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button {
                        Task { await submitAskQuestion() }
                    } label: {
                        Image(systemName: askInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "mic" : "arrow.up.circle.fill")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(askInputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary : OrynTokens.accent)
                    }
                    .buttonStyle(.plain)
                    .help("Ask local AI about this recording")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: 340)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            )

            Spacer()

            // Emoji Reactions + Comment Pill
            HStack(spacing: 6) {
                ForEach(["❤️", "👍", "🔥", "👏", "🙌", "👀"], id: \.self) { emoji in
                    Button {
                        selectedReaction = emoji
                        coordinator.showToast("Reacted \(emoji)")
                    } label: {
                        Text(emoji)
                            .font(.system(size: 15))
                            .padding(4)
                            .background(
                                Circle()
                                    .fill(selectedReaction == emoji ? OrynTokens.accent.opacity(0.15) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }

                Divider()
                    .frame(height: 18)
                    .padding(.horizontal, 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSidebarVisible = true
                        sidebarTab = 2
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        isCommentFieldFocused = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left")
                            .font(.system(size: 13, weight: .medium))
                        Text("Comment")
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.11), lineWidth: 1)
            )
        }
    }

    private func askAnswerBanner(_ answer: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(OrynTokens.accent)
            Text(answer)
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                askAnswerText = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(OrynTokens.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(OrynTokens.accent.opacity(0.22), lineWidth: 1)
        )
    }

    // MARK: - Right Inspector Sidebar (Chapters, Transcript, Comments, Share/Tools)

    private var rightInspectorSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Top Icon Tab Bar
            HStack(spacing: 6) {
                sidebarIconTab(tag: 0, icon: "bookmark", tooltip: "Chapters")
                sidebarIconTab(tag: 1, icon: "text.alignleft", tooltip: "Transcript")
                sidebarIconTab(tag: 2, icon: "bubble.left", tooltip: "Comments (\(coordinator.activeComments.count))")
                sidebarIconTab(tag: 3, icon: "slider.horizontal.3", tooltip: "Share, Trim & Tasks")

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isSidebarVisible = false
                    }
                } label: {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .help("Collapse Sidebar")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
                    switch sidebarTab {
                    case 0:
                        chaptersSidebarContent
                    case 1:
                        transcriptSidebarContent
                    case 2:
                        commentsPanel
                    default:
                        VStack(alignment: .leading, spacing: OrynTokens.spaceLG) {
                            sharingAndStorageCard
                            if recording.hasLocalCopy && recording.durationSeconds > 0.5 {
                                trimAndReplaceCard
                            }
                            questionsPanel
                            tasksPanel
                        }
                    }
                }
                .padding(16)
            }
        }
    }

    private func sidebarIconTab(tag: Int, icon: String, tooltip: String) -> some View {
        let isActive = sidebarTab == tag
        return Button {
            sidebarTab = tag
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? Color.primary : Color.secondary)
                .frame(width: 34, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isActive ? Color(nsColor: .windowBackgroundColor) : Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isActive ? Color.primary.opacity(0.12) : Color.clear, lineWidth: 1)
                )
                .shadow(color: isActive ? .black.opacity(0.06) : .clear, radius: 3, y: 1)
        }
        .buttonStyle(.plain)
        .help(tooltip)
    }

    private var chaptersSidebarContent: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            Button {
                Task { await coordinator.runLocalAIAnalysis(for: recording.id) }
            } label: {
                HStack(spacing: 6) {
                    if coordinator.isAnalyzingAI {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(coordinator.isAnalyzingAI ? "Generating Chapters…" : "Add Chapters")
                        .font(.callout.weight(.medium))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(!recording.hasLocalCopy || coordinator.isAnalyzingAI)

            if let ai = recording.aiInsights, !ai.chapters.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(ai.chapters) { ch in
                        Button {
                            player?.seek(to: CMTime(seconds: Double(ch.timestampMs) / 1000.0, preferredTimescale: 600))
                            player?.play()
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Text(TimestampFormatter.formatMilliseconds(ch.timestampMs))
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(OrynTokens.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(OrynTokens.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                                Text(ch.summary)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(8)
                            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Text(recording.aiInsights != nil ? "Your audio can't be transcribed." : "Click + Add Chapters to analyze your recording locally.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
    }

    private var transcriptSidebarContent: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            if let ai = recording.aiInsights, !ai.transcriptFullText.isEmpty {
                HStack {
                    Text("Transcript")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(ai.engineUsed)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if !ai.summary.isEmpty {
                    Text(ai.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(10)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                Text(ai.transcriptFullText)
                    .font(.callout)
                    .textSelection(.enabled)
                    .environment(\.layoutDirection, ai.detectedLocale.hasPrefix("ar") ? .rightToLeft : .leftToRight)
            } else {
                Button {
                    Task { await coordinator.runLocalAIAnalysis(for: recording.id) }
                } label: {
                    HStack(spacing: 6) {
                        if coordinator.isAnalyzingAI {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "waveform")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        Text(coordinator.isAnalyzingAI ? "Transcribing…" : "Transcribe Audio")
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!recording.hasLocalCopy || coordinator.isAnalyzingAI)

                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(.secondary)
                    Text(recording.aiInsights != nil ? "Your audio can't be transcribed." : "Generate an on-device transcript from your recording.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - Helpers

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if let current = player.currentItem?.currentTime(),
               let duration = player.currentItem?.duration,
               duration.seconds > 0,
               current.seconds >= duration.seconds - 0.1 {
                player.seek(to: .zero)
            }
            player.play()
            isPlaying = true
        }
    }

    private func submitAskQuestion() async {
        let query = askInputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        isAskingAI = true
        defer { isAskingAI = false }

        if recording.aiInsights == nil && recording.hasLocalCopy {
            await coordinator.runLocalAIAnalysis(for: recording.id)
        }

        if let insights = coordinator.selectedRecording?.aiInsights ?? recording.aiInsights {
            let lowered = query.lowercased()
            let matchingChapter = insights.chapters.first { $0.summary.lowercased().contains(lowered) }
            if let matchingChapter {
                askAnswerText = "At \(TimestampFormatter.formatMilliseconds(matchingChapter.timestampMs)): \(matchingChapter.summary)"
            } else if !insights.summary.isEmpty {
                askAnswerText = insights.summary
            } else if !insights.transcriptFullText.isEmpty {
                askAnswerText = String(insights.transcriptFullText.prefix(240))
            } else {
                askAnswerText = "Your audio can't be transcribed for Q&A yet."
            }
        } else {
            askAnswerText = "Run local analysis or record with audio to ask questions about this video."
        }
        askInputText = ""
    }

    private var formattedDurationCompact: String {
        let totalSeconds = Int(recording.durationSeconds.rounded())
        if totalSeconds >= 60 {
            let mins = totalSeconds / 60
            return "\(mins)m"
        }
        return "\(max(1, totalSeconds))s"
    }

    private var formattedCreatedDate: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy"
        return formatter.string(from: recording.createdAt)
    }

    private var sharingAndStorageCard: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            HStack {
                Label("Storage & Branded Sharing", systemImage: "person.badge.key.fill")
                    .font(.headline)
                Spacer()
                Text("\(recording.resolutionLabel) • \(recording.frameRate) FPS • v\(recording.version)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let shareURL = recording.brandedShareURL {
                HStack {
                    Text(shareURL)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1)
                    Spacer()
                    Button("Copy Link") { coordinator.copyShareLink(for: recording) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    if let url = URL(string: shareURL) {
                        Button("Open Page") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Button("Rotate URL") {
                        Task { await coordinator.updateSharingMode(recording, visibility: recording.sharingVisibility, rotateLink: true) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if recording.publicShareID != nil, recording.sharingVisibility == .anyoneWithLink {
                HStack {
                    if recording.hasLocalCopy {
                        Button("Create & Copy AI Link…") { confirmAILink = true }
                            .buttonStyle(.bordered)
                            .confirmationDialog("Share recording context with AI?", isPresented: $confirmAILink, titleVisibility: .visible) {
                                Button("Create & Copy AI Link") {
                                    Task { await coordinator.createAndCopyAILink(for: recording.id) }
                                }
                            } message: {
                                Text("Oryn uploads sampled screenshots and any available transcript. Anyone with the AI link can read them. Creating a new AI link replaces the previous one.")
                            }
                    }
                    Button("Disable AI Link") {
                        Task { await coordinator.disableAILink(for: recording) }
                    }
                    .buttonStyle(.bordered)
                    if coordinator.isPreparingAILink {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .disabled(coordinator.isPreparingAILink)
            }

            VStack(alignment: .leading, spacing: OrynTokens.spaceSM) {
                Picker("Visibility", selection: Binding(
                    get: { recording.sharingVisibility },
                    set: { newVis in
                        Task { await coordinator.updateSharingMode(recording, visibility: newVis) }
                    }
                )) {
                    ForEach(SharingVisibility.allCases) { vis in
                        Text(vis.displayName).tag(vis)
                    }
                }

                HStack {
                    if !recording.hasCloudCopy {
                        Button("Upload to Google Drive") {
                            Task { await coordinator.uploadOrRetryRecording(recording) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        if let driveWeb = recording.providerWebViewURL, let url = URL(string: driveWeb) {
                            Button("Open in Drive") { NSWorkspace.shared.open(url) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        if recording.sharingStatus == .active {
                            Button("Revoke") {
                                Task { await coordinator.revokeSharing(recording) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }

                    Spacer()

                    Menu("Manage Copies") {
                        if recording.hasLocalCopy {
                            Button("Export MP4 Copy…") { coordinator.exportRecordingLocally(recording) }
                            Button("Delete Local Mac Copy Only", role: .destructive) {
                                Task { await coordinator.deleteLocalCopyOnly(recording) }
                            }
                        }
                        if recording.hasCloudCopy {
                            Button("Delete Google Drive Cloud File…", role: .destructive) {
                                confirmCloudDelete = true
                            }
                        }
                    }
                    .controlSize(.small)
                }
            }

            Text(recording.sharingVisibility.privacyDisclosure)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .orynCard()
    }

    private var trimAndReplaceCard: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceSM) {
            Text("Trim & Versioned Link")
                .font(.headline)
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Start (\(TimestampFormatter.formatDurationSeconds(trimStart)))") {
                    Slider(value: $trimStart, in: 0...max(0.1, recording.durationSeconds - 0.2))
                }
                LabeledContent("End (\(TimestampFormatter.formatDurationSeconds(trimEnd)))") {
                    Slider(value: $trimEnd, in: min(recording.durationSeconds, trimStart + 0.2)...max(0.5, recording.durationSeconds))
                }
            }
            HStack {
                Button("Save Trimmed Copy") {
                    Task { await coordinator.trimRecording(recording, startSeconds: trimStart, endSeconds: trimEnd, replaceInPlace: false) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button("Trim & Replace") {
                    Task { await coordinator.trimRecording(recording, startSeconds: trimStart, endSeconds: trimEnd, replaceInPlace: true) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Button("Re-Record & Keep Same Share Link") {
                Task { await coordinator.startRecordingFlow(replacingRecording: recording) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .orynCard()
    }

    private var commentsPanel: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            if recording.publicShareID == nil {
                Text("Publish a branded share link to synchronize comments with collaborators.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Add a comment…", text: $newCommentText)
                        .textFieldStyle(.roundedBorder)
                        .focused($isCommentFieldFocused)
                    HStack {
                        TextField("MM:SS (Optional)", text: $newCommentTimestampStr)
                            .frame(width: 110)
                            .textFieldStyle(.roundedBorder)
                        Spacer()
                        Button("Post") {
                            let ts = TimestampFormatter.parseToMilliseconds(newCommentTimestampStr)
                            let body = newCommentText
                            newCommentText = ""
                            Task { await coordinator.postOwnerComment(for: recording, body: body, timestampMs: ts) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                ForEach(coordinator.activeComments) { comment in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(comment.authorName).font(.subheadline.weight(.semibold))
                            if let ts = comment.timestampMs {
                                Button(TimestampFormatter.formatMilliseconds(ts)) {
                                    player?.seek(to: CMTime(seconds: Double(ts) / 1000.0, preferredTimescale: 600))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                            Spacer()
                            Button("Create Task") {
                                Task {
                                    await coordinator.createOwnerTask(
                                        for: recording,
                                        title: comment.body,
                                        priority: .medium,
                                        timestampMs: comment.timestampMs,
                                        relatedCommentID: comment.id
                                    )
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                        Text(comment.body).font(.callout)
                    }
                    .padding(10)
                    .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var questionsPanel: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            if recording.publicShareID == nil {
                Text("Publish a share link first to attach interactive questions, polls, or approval prompts.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Type", selection: $newQuestionKind) {
                        ForEach(InteractiveQuestionKind.allCases) { k in Text(k.displayName).tag(k) }
                    }
                    TextField("Prompt or decision question…", text: $newQuestionTitle)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        TextField("Options (comma-separated)", text: $newQuestionOptionsCSV)
                            .textFieldStyle(.roundedBorder)
                        Button("Add") {
                            let opts = newQuestionOptionsCSV.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                            let title = newQuestionTitle
                            newQuestionTitle = ""
                            Task { await coordinator.createOwnerQuestion(for: recording, kind: newQuestionKind, title: title, options: opts, timestampMs: nil) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                ForEach(coordinator.activeQuestions) { q in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(q.title).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("\(q.totalResponses) responses").font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(q.options) { opt in
                            HStack {
                                Text("• \(opt.label)").font(.callout)
                                Spacer()
                                Text("\(opt.voteCount) votes").font(.caption.monospacedDigit())
                            }
                        }
                    }
                    .padding(8)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
        .orynCard()
    }

    private var tasksPanel: some View {
        VStack(alignment: .leading, spacing: OrynTokens.spaceMD) {
            if recording.publicShareID == nil {
                Text("Publish a share link first to track collaborative action items.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("New action item…", text: $newTaskTitle)
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Picker("Priority", selection: $newTaskPriority) {
                            ForEach(TaskPriority.allCases) { p in Text(p.rawValue.capitalized).tag(p) }
                        }
                        Spacer()
                        Button("Add Task") {
                            let t = newTaskTitle
                            newTaskTitle = ""
                            Task { await coordinator.createOwnerTask(for: recording, title: t, priority: newTaskPriority, timestampMs: nil) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }

                ForEach(coordinator.activeTasks) { task in
                    HStack {
                        Button {
                            Task { await coordinator.toggleTaskCompletion(task, for: recording) }
                        } label: {
                            Image(systemName: task.status == .completed ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(task.status == .completed ? OrynTokens.successGreen : .secondary)
                        }
                        .buttonStyle(.plain)

                        Text(task.title)
                            .strikethrough(task.status == .completed)
                        Spacer()
                        StatusBadgeView(label: task.priority.rawValue.uppercased(), systemImage: "flag.fill", tint: OrynTokens.accent)
                    }
                    .padding(6)
                }
            }
        }
        .orynCard()
    }
}
