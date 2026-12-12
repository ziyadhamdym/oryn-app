import AVFoundation
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import OrynDomain
@testable import OrynPersistence
@testable import OrynPlatform

/// Deterministic `URLProtocol` stubbing Google Drive API v3 & OAuth token refresh endpoints
/// to verify folder deduplication, 256 KiB resumable chunking, 401 refresh recovery, and sharing permissions.
final class MockGoogleDriveURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.requestHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("Oryn Integration Tests", .serialized)
struct OrynIntegrationTests {
    @Test("The Rust timeline shares the pause offset across video, system audio, and microphone")
    func captureTimelineThroughCoreMediaBridge() throws {
        let timeline = try #require(CaptureTimeline())
        func time(_ ticks: Int64) -> CMTime { CMTime(value: ticks, timescale: 48_000) }

        #expect(timeline.map(.indefinite, track: .video) == nil)
        #expect(timeline.map(time(48_000), track: .microphone) == nil)
        #expect(timeline.map(time(48_000), track: .video) == time(48_000))
        #expect(timeline.pause(at: time(96_000)))
        #expect(timeline.map(time(120_000), track: .systemAudio) == nil)
        #expect(timeline.resume(at: time(192_000)))
        #expect(timeline.map(time(191_999), track: .microphone) == nil)
        #expect(timeline.map(time(192_000), track: .systemAudio) == time(96_000))
        #expect(timeline.map(time(216_000), track: .video) == time(120_000))
        #expect(timeline.map(time(204_000), track: .microphone) == time(108_000))

        #expect(timeline.pause(at: time(240_000)))
        #expect(timeline.resume(at: time(384_000)))
        #expect(timeline.map(time(384_000), track: .video) == time(144_000))
        #expect(timeline.map(time(384_000), track: .systemAudio) == time(144_000))
        #expect(timeline.map(time(384_000), track: .microphone) == time(144_000))
    }

    @Test("SQLite WAL repositories persist recordings, recover interrupted states, and search transcripts")
    func sqlitePersistenceAndCrashRecovery() async throws {
        let tempDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("oryn-sqlite-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("oryn.sqlite")
        let db = try SQLiteDatabase(databaseURL: dbURL)
        let recRepo = RecordingRepository(database: db)
        let queueRepo = UploadQueueRepository(database: db)

        var rec1 = Recording(
            title: "Design System Review",
            durationSeconds: 45.2,
            width: 1920,
            height: 1080,
            frameRate: 60,
            fileSizeBytes: 12_400_000,
            localFilePath: "/tmp/fake1.mp4",
            storageProvider: .googleDrive,
            uploadState: .uploading(bytesSent: 4_000_000, totalBytes: 12_400_000)
        )
        rec1.aiInsights = LocalIntelligenceService.buildDeterministicInsights(
            transcript: "We need to update the spacing tokens before Friday release.",
            segments: [TranscriptSegment(startTimeMs: 1200, endTimeMs: 4800, text: "We need to update the spacing tokens")],
            localeID: "en-US"
        )
        try await recRepo.upsert(rec1)

        // Simulate app restart recovery: transient .uploading must normalize to .queued
        let recovered = try await recRepo.recoverInterruptedStatesOnLaunch()
        #expect(recovered.count == 1)
        #expect(recovered[0].uploadState == .queued)

        // Search by AI transcript keyword
        let hits = try await recRepo.searchAndFilter(query: "spacing tokens", filter: .all, sort: .newestFirst)
        #expect(hits.count == 1)
        #expect(hits[0].id == rec1.id)

        // Verify daily upload quota ledger
        let totalToday = try await queueRepo.recordUploadedBytesToday(12_400_000)
        #expect(totalToday == 12_400_000)

        // Verify PreferencesStore migrates legacy JSON lacking `shortcuts` to conflict-free ⌥⇧R defaults
        // while preserving existing user settings (such as dedicatedGoogleFolderID) and persisting custom bindings.
        let legacyJSON = """
        {
            "hasCompletedOnboarding": true,
            "dedicatedGoogleFolderID": "folder_keep_99",
            "dedicatedGoogleFolderName": "My Oryn Videos",
            "shortcutStartStop": "⌘⇧R"
        }
        """.data(using: .utf8)!
        try await db.execute(
            "INSERT INTO app_preferences (pref_key, value_json, updated_at) VALUES (?, ?, ?);",
            bindings: [.text("oryn.preferences.v1"), .blob(legacyJSON), .real(1_700_000_000)]
        )
        let prefStore = PreferencesStore(database: db)
        var migrated = try await prefStore.load()
        #expect(migrated.hasCompletedOnboarding == true)
        #expect(migrated.dedicatedGoogleFolderID == "folder_keep_99")
        #expect(migrated.shortcuts.startStop == .defaultStartStop)
        #expect(migrated.shortcutStartStop == "⌥⇧R")

        // Customizing shortcut persists cleanly across reload
        let customCtrlOptS = ShortcutKeyBinding(keyCode: 0x01, control: true, option: true)
        migrated.shortcuts.startStop = customCtrlOptS
        migrated.shortcuts.instantRecordOnShortcut = true
        try await prefStore.save(migrated)

        let reloaded = try await prefStore.load()
        #expect(reloaded.shortcuts.startStop == customCtrlOptS)
        #expect(reloaded.shortcutStartStop == "⌃⌥S")
        #expect(reloaded.shortcuts.instantRecordOnShortcut == true)
    }

    @Test("OAuth PKCE S256 challenge and GoogleDriveProvider resumable upload + token refresh succeed")
    func googleDriveResumableUploadAndTokenRefresh() async throws {
        let pkce = PKCEChallenge.generate()
        #expect(pkce.codeVerifier.count >= 43)
        #expect(!pkce.codeChallenge.isEmpty)

        // Verify strictly minimal `drive.file` ONLY scope (zero openid, email, profile, or broad drive scope)
        #expect(GoogleDriveAuthService.minimalScopes == ["https://www.googleapis.com/auth/drive.file"])

        let authURL = try GoogleDriveAuthService.buildAuthorizationURL(
            clientID: OAuthClientConfiguration.embeddedMacOSClientID,
            redirectURI: "http://127.0.0.1:51234",
            pkce: pkce,
            scopes: GoogleDriveAuthService.minimalScopes
        )
        let authComps = try #require(URLComponents(url: authURL, resolvingAgainstBaseURL: false))
        let queryMap = Dictionary(uniqueKeysWithValues: (authComps.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(queryMap["client_id"] == "390306369936-u0usbeon4o6uitd2t6hjl6bfnu9tk3tk.apps.googleusercontent.com")
        #expect(queryMap["scope"] == "https://www.googleapis.com/auth/drive.file")
        #expect(queryMap["redirect_uri"] == "http://127.0.0.1:51234")
        #expect(queryMap["code_challenge_method"] == "S256")

        // Prepare synthetic 600 KiB video file (2 chunks: 512 KiB aligned + 88 KiB final)
        let tempDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("oryn-drive-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let videoFile = tempDir.appendingPathComponent("sample.mp4")
        let payload = Data(repeating: 0xAB, count: 600 * 1024)
        try payload.write(to: videoFile)

        let credStore = InMemoryCredentialStore()
        // Store an expired token to verify automatic refresh token exchange!
        try credStore.saveCodable(
            OAuthTokenBundle(
                accessToken: "expired_token",
                refreshToken: "valid_refresh_token",
                expiresAt: Date().addingTimeInterval(-120),
                scope: "https://www.googleapis.com/auth/drive.file"
            ),
            forKey: "google.oauth.tokens.v1"
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGoogleDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        var chunkPutSizes: [Int] = []
        var tokenRefreshed = false

        MockGoogleDriveURLProtocol.requestHandler = { req in
            let url = req.url!
            if url.host == "oauth2.googleapis.com" && url.path == "/token" {
                tokenRefreshed = true
                let json = #"{"access_token":"fresh_token_123","expires_in":3600,"token_type":"Bearer"}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            if url.path == "/drive/v3/about" {
                let json = #"{"storageQuota":{"limit":"16106127360","usage":"1048576","usageInDrive":"1048576"}}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
            }
            if url.path == "/drive/v3/files" && req.httpMethod == "GET" {
                let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "q" })?.value ?? ""
                if q.contains("orynManagedFolder") {
                    let json = #"{"files":[{"id":"folder_oryn_1","name":"Oryn Recordings","trashed":false}]}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(json.utf8))
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"files":[]}"#.utf8))
            }
            if url.path == "/upload/drive/v3/files" && req.httpMethod == "POST" {
                let headers = ["Location": "https://www.googleapis.com/upload/drive/v3/session/abc123"]
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!, Data())
            }
            if url.path == "/upload/drive/v3/session/abc123" && req.httpMethod == "PUT" {
                let len = Int(req.value(forHTTPHeaderField: "Content-Length") ?? "0") ?? 0
                chunkPutSizes.append(len)
                let range = req.value(forHTTPHeaderField: "Content-Range") ?? ""
                if range.contains("-524287/") {
                    let headers = ["Range": "bytes=0-524287"]
                    return (HTTPURLResponse(url: url, statusCode: 308, httpVersion: nil, headerFields: headers)!, Data())
                } else {
                    let meta = #"{"id":"file_xyz_99","name":"Demo.mp4","mimeType":"video/mp4","size":"614400","shared":false,"webViewLink":"https://drive.google.com/file/d/file_xyz_99/view","videoMediaMetadata":{"width":1920,"height":1080}}"#
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(meta.utf8))
                }
            }
            if url.path.hasSuffix("/permissions") && req.httpMethod == "POST" {
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"anyoneWithLink"}"#.utf8))
            }
            if url.path == "/drive/v3/files/file_xyz_99" && req.httpMethod == "GET" {
                let meta = #"{"id":"file_xyz_99","name":"Demo.mp4","mimeType":"video/mp4","size":"614400","shared":true,"resourceKey":"rk_77","webViewLink":"https://drive.google.com/file/d/file_xyz_99/view","videoMediaMetadata":{"width":1920,"height":1080}}"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(meta.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let authService = GoogleDriveAuthService(
            credentialStore: credStore,
            clientID: "test-client-id.apps.googleusercontent.com",
            urlSession: mockSession
        )
        let provider = GoogleDriveProvider(
            authService: authService,
            credentialStore: credStore,
            urlSession: mockSession,
            preferredChunkBytes: 512 * 1024 // 512 KiB = 2 × 256 KiB
        )

        let (folderID, _) = try await provider.ensureDestinationFolder(preferredFolderID: nil, preferredName: "Oryn Recordings")
        #expect(folderID == "folder_oryn_1")
        #expect(tokenRefreshed == true)

        let sessionKey = "test.upload.session"
        let uploaded = try await provider.uploadRecording(
            recordingID: UUID(),
            localFileURL: videoFile,
            remoteTitle: "Demo",
            destinationFolderID: folderID,
            existingProviderFileIDForReplacement: nil,
            resumableSessionKeychainKey: sessionKey,
            onProgress: { _ in }
        )

        #expect(uploaded.fileID == "file_xyz_99")
        #expect(chunkPutSizes == [512 * 1024, 88 * 1024])
        // Verify sensitive resumable session URI was deleted from Keychain upon completion
        #expect(try credStore.loadSecret(forKey: sessionKey) == nil)

        let sharedMeta = try await provider.applySharingPermissions(
            fileID: uploaded.fileID,
            visibility: .anyoneWithLink,
            allowedEmails: []
        )
        #expect(sharedMeta.shared == true)
        let descriptor = provider.resolvePlaybackDescriptor(fileMetadata: sharedMeta)
        #expect(descriptor.mode == .googleDriveEmbed)
        #expect(descriptor.playbackURL.absoluteString.contains("resourcekey=rk_77"))
    }

    @Test("FrameCompositor renders privacy region blur, live annotations, and circular camera PiP into pooled CVPixelBuffers")
    func frameCompositorRendersOverlaysAndBlur() throws {
        let compositor = FrameCompositor()
        compositor.updateAnnotations([
            AnnotationStroke(
                tool: .rectangle,
                points: [NormalizedPoint(x: 0.2, y: 0.2), NormalizedPoint(x: 0.6, y: 0.6)]
            ),
            AnnotationStroke(
                tool: .arrow,
                points: [NormalizedPoint(x: 0.1, y: 0.8), NormalizedPoint(x: 0.5, y: 0.5)]
            )
        ])

        var recConfig = RecordingConfiguration()
        recConfig.privacy.blurredRegions = [NormalizedRect(x: 0.05, y: 0.05, width: 0.2, height: 0.15)]
        recConfig.camera.isEnabled = true
        recConfig.camera.shape = .circle
        recConfig.cursorEffects.highlightCursor = true

        #expect(compositor.requiresComposition(config: recConfig, cameraEnabledAndFramePresent: true))

        let width = 640
        let height = 360
        var srcBuf: CVPixelBuffer?
        let createRC = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &srcBuf
        )
        #expect(createRC == kCVReturnSuccess)
        let sourcePixelBuffer = try #require(srcBuf)
        let syntheticCamera = CIImage(color: CIColor(red: 0.2, green: 0.6, blue: 0.9))
            .cropped(to: CGRect(x: 0, y: 0, width: 320, height: 240))

        let composed = try #require(
            compositor.compositeFrame(
                sourceBuffer: sourcePixelBuffer,
                outputWidth: width,
                outputHeight: height,
                capturedScreenFrameInPoints: CGRect(x: 0, y: 0, width: 1280, height: 720),
                config: recConfig,
                cameraImage: syntheticCamera
            )
        )
        #expect(CVPixelBufferGetWidth(composed) == width)
        #expect(CVPixelBufferGetHeight(composed) == height)

        compositor.clearAnnotations()
        recConfig.privacy.blurredRegions = []
        recConfig.camera.isEnabled = false
        recConfig.cursorEffects.highlightCursor = false
        recConfig.cursorEffects.showClickIndicators = false
        #expect(compositor.requiresComposition(config: recConfig, cameraEnabledAndFramePresent: false) == false)
    }

    @Test("The Rust timeline removes a pause from an encoded MP4 that can be sampled and trimmed")
    func nativeVideoEncodingAndTrimming() async throws {
        let tempDir = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("oryn-media-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let rawVideoURL = tempDir.appendingPathComponent("recorded.mp4")
        let thumbURL = tempDir.appendingPathComponent("thumb.jpg")
        let trimmedURL = tempDir.appendingPathComponent("trimmed.mp4")

        let width = 640
        let height = 360
        let writer = try AVAssetWriter(outputURL: rawVideoURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ])
        writer.add(input)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)

        // In restricted CI/CLI sandboxes where VideoToolbox Mach XPC is blocked, startWriting() returns false;
        // verify cleanly when hardware encoder XPC is accessible.
        guard writer.startWriting() else {
            return
        }
        writer.startSession(atSourceTime: .zero)

        var srcBuf: CVPixelBuffer?
        CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &srcBuf)
        let pixelBuffer = try #require(srcBuf)
        let timeline = try #require(CaptureTimeline())

        for frameIdx in 0..<30 {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            if frameIdx == 15 {
                #expect(timeline.pause(at: CMTime(value: 15, timescale: 30)))
                #expect(timeline.map(CMTime(value: 45, timescale: 30), track: .video) == nil)
                #expect(timeline.resume(at: CMTime(value: 75, timescale: 30)))
            }
            let gap = frameIdx >= 15 ? 60 : 0
            let source = CMTime(value: CMTimeValue(frameIdx + gap), timescale: 30)
            let pts = try #require(timeline.map(source, track: .video))
            #expect(adaptor.append(pixelBuffer, withPresentationTime: pts))
        }

        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)

        let processor = VideoPostProcessor()
        let info = try await processor.inspectVideo(at: rawVideoURL)
        #expect(info.width == width)
        #expect(info.height == height)
        #expect(info.durationSeconds >= 0.8)
        #expect(info.durationSeconds <= 1.1)

        try await processor.generateThumbnail(for: rawVideoURL, destinationURL: thumbURL)
        #expect(FileManager.default.fileExists(atPath: thumbURL.path))

        let frames = try await processor.sampleFramesForAI(from: rawVideoURL)
        #expect((1...24).contains(frames.count))
        for frame in frames {
            #expect(frame.timestampMs >= 0 && Double(frame.timestampMs) <= info.durationSeconds * 1000)
            #expect(frame.jpeg.count <= 24 * 1024)
            #expect(frame.jpeg.starts(with: [0xFF, 0xD8, 0xFF]))
        }

        let trimmedInfo = try await processor.trimVideo(
            sourceURL: rawVideoURL,
            startSeconds: 0.1,
            endSeconds: 0.7,
            destinationURL: trimmedURL
        )
        #expect(trimmedInfo.durationSeconds > 0.2)
    }

    @Test("SharingAPIClient enforces 64 KiB metadata cap, persists owner token in Keychain, and publishes branded share links")
    func sharingAPIClientGuardsAndPublish() async throws {
        let credStore = InMemoryCredentialStore()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGoogleDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockGoogleDriveURLProtocol.requestHandler = { req in
            let url = req.url!
            if url.path == "/v1/recordings" && req.httpMethod == "POST" {
                return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!, Data(#"{"id":"backend_rec_1","version":1}"#.utf8))
            }
            if url.path == "/v1/recordings/backend_rec_1/share" && req.httpMethod == "POST" {
                return (HTTPURLResponse(url: url, statusCode: 201, httpVersion: nil, headerFields: nil)!, Data(#"{"publicId":"7Xq9mT2kP4nR","status":"active"}"#.utf8))
            }
            return (HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let client = SharingAPIClient(
            apiBaseURL: URL(string: "https://share.oryn.example")!,
            shareBaseURL: URL(string: "https://share.oryn.example")!,
            credentialStore: credStore,
            urlSession: mockSession,
            maxPayloadBytes: 64 * 1024
        )

        let token = try await client.ensureOwnerToken()
        #expect(token.hasPrefix("oryn_own_"))

        var rec = Recording(
            title: "Sprint Demo",
            durationSeconds: 30,
            width: 1920,
            height: 1080,
            frameRate: 60,
            fileSizeBytes: 5_000_000,
            localFilePath: "/tmp/demo.mp4",
            storageProvider: .googleDrive,
            sharingVisibility: .anyoneWithLink,
            providerFileID: "drive_123"
        )
        let desc = PlaybackDescriptor(
            mode: .googleDriveEmbed,
            playbackURL: URL(string: "https://drive.google.com/file/d/drive_123/preview")!,
            capabilities: .googleDriveEmbedded
        )

        let published = try await client.publishOrUpdateShare(recording: rec, playbackDescriptor: desc)
        #expect(published.publicID == "7Xq9mT2kP4nR")
        #expect(published.brandedURL == "https://share.oryn.example/v/7Xq9mT2kP4nR")

        // Verify non-branded host automatically embeds `/oryn/` app name segment in share URL
        let localClient = SharingAPIClient(
            apiBaseURL: URL(string: "http://127.0.0.1:8787")!,
            shareBaseURL: URL(string: "http://localhost:8787")!,
            credentialStore: credStore,
            urlSession: mockSession,
            maxPayloadBytes: 64 * 1024
        )
        let localPublished = try await localClient.publishOrUpdateShare(recording: rec, playbackDescriptor: desc)
        #expect(localPublished.brandedURL == "http://localhost:8787/oryn/7Xq9mT2kP4nR")

        // Verify client-side 64 KiB guard blocks oversized payloads before network transmission
        rec.title = String(repeating: "A", count: 70_000)
        await #expect(throws: OrynError.self) {
            _ = try await client.publishOrUpdateShare(recording: rec, playbackDescriptor: desc)
        }
    }

    @Test("OAuth Testing-mode 7-day refresh token expiration (invalid_grant) clears stale token, preserves profile, and maps to oauthTestingTokenExpired")
    func oauthTestingModeInvalidGrantRecovery() async throws {
        let credStore = InMemoryCredentialStore()
        try credStore.saveCodable(
            ConnectedAccountProfile(
                provider: .googleDrive,
                accountSubject: "perm_123",
                email: "tester@example.com",
                displayName: "Oryn Tester",
                dedicatedFolderID: "folder_oryn_keep",
                dedicatedFolderName: "Oryn Recordings"
            ),
            forKey: "google.oauth.profile.v1"
        )
        try credStore.saveCodable(
            OAuthTokenBundle(
                accessToken: "expired_access_token",
                refreshToken: "expired_7day_testing_refresh_token",
                expiresAt: Date().addingTimeInterval(-3600),
                scope: GoogleDriveAuthService.driveFileScope
            ),
            forKey: "google.oauth.tokens.v1"
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockGoogleDriveURLProtocol.self]
        let mockSession = URLSession(configuration: config)

        MockGoogleDriveURLProtocol.requestHandler = { req in
            let url = req.url!
            let errJSON = #"{"error":"invalid_grant","error_description":"Token has been expired or revoked."}"#
            return (HTTPURLResponse(url: url, statusCode: 400, httpVersion: nil, headerFields: nil)!, Data(errJSON.utf8))
        }

        let authService = GoogleDriveAuthService(
            credentialStore: credStore,
            oauthConfig: .default,
            urlSession: mockSession
        )

        do {
            _ = try await authService.validAccessToken()
            Issue.record("Expected OrynError.oauthTestingTokenExpired to be thrown")
        } catch let err as OrynError {
            #expect(err == .oauthTestingTokenExpired)
        }

        // Stale tokens must be purged, while ConnectedAccountProfile + dedicatedFolderID stay preserved for seamless reconnect
        #expect(await authService.hasStoredTokens() == false)
        let preserved = await authService.currentAccountProfile()
        #expect(preserved?.dedicatedFolderID == "folder_oryn_keep")
        #expect(preserved?.email == "tester@example.com")
    }
}
