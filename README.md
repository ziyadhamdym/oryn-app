# Oryn — Native macOS Screen Recording & Interactive Video Collaboration Platform

> **Your recordings. Your storage. Your rules.**

Oryn is a native macOS 26 / 27 screen recording and asynchronous video collaboration platform built with **Swift 6.4**, **SwiftUI**, **AppKit**, **ScreenCaptureKit**, **AVFoundation**, **VideoToolbox**, **CoreImage / Metal**, **SQLite3 WAL**, and a lightweight **zero-video-bandwidth** `/v1` metadata & branded viewing companion service.

---

## Core Architectural Guarantees

1. **Bring Your Own Storage (BYOS)**: Recordings are finalized locally as fast-start H.264/AAC MP4 files and uploaded directly from the user's Mac to their own Google Drive (`drive.file` minimal scope).
2. **Zero Video Storage or Relay on Oryn Infrastructure**: The backend rejects `video/*`, `audio/*`, `multipart/form-data`, and `application/octet-stream` requests (`HTTP 415 MEDIA_PAYLOAD_FORBIDDEN`). Video bytes flow strictly between the user's Mac, their cloud storage provider, and authorized viewers. Metadata requests have a `64 KiB` cap. Publishing an AI link explicitly uploads a bounded package of screenshots and transcript text.
3. **Offline-First Native Reliability**: Users can launch Oryn, record displays/windows/apps/regions with camera PiP, microphone, system audio, cursor highlights, privacy region blur, and live annotations, preview/trim locally, and manage their library completely offline.
4. **Honest Capability-Aware Playback**: The branded web viewer (`/v/:publicId`) dynamically adapts to verified provider capabilities (`GoogleDriveEmbeddedPlayer`, `DirectMediaPlayer`, `YouTubeEmbeddedPlayer`)—never faking synchronized timestamps or spatial canvas overlays over cross-origin sandboxed players that do not support them.

---

## Repository Layout

- `Package.swift` & `Oryn.xcodeproj` — Reproducible Swift 6 package & native macOS Xcode project (`macOS 26.0+` deployment target, `macOS 27.0` `@available` checks)
- `App/` — `OrynApp.swift` entry point, `Info.plist` usage descriptions, and `Oryn.entitlements` (Hardened Runtime)
- `Sources/OrynDomain/` — Platform-independent models, `RecordingStateMachine`, `UploadStateMachine`, `StorageProvider` & `PlayerCapabilities`, spatial coordinate math, Base62 public ID generator, and `RetryPolicy`
- `Sources/OrynPersistence/` — ACID `SQLite3` WAL database actor, `RecordingRepository`, `UploadQueueRepository`, and `PreferencesStore`
- `Sources/OrynPlatform/` — `NativeScreenRecorder` (`ScreenCaptureKit` + `AVAssetWriter`), `CameraCaptureService`, `AudioCaptureService`, `FrameCompositor` (Metal/CoreImage), `RollingBufferController` (`SCClipBufferingOutput` on macOS 27 + segmented ring buffer fallback), `VideoPostProcessor`, `KeychainCredentialStore`, `GoogleDriveAuthService` (OAuth 2.0 + PKCE S256), `GoogleDriveProvider`, `UploadQueueCoordinator`, `SharingAPIClient`, `LocalIntelligenceService`, global hotkeys, and floating `NSPanel` HUDs
- `Sources/OrynAppUI/` — Design system (Liquid Glass floating controls), onboarding, menu bar popover, recording setup & HUD, library, video trimmer, collaboration inspector, and 7-tab Settings window
- `Tests/` — `OrynDomainTests` (unit) and `OrynIntegrationTests` (SQLite recovery, OAuth PKCE, resumable Drive chunking, native MP4 composition & trimming)
- `Backend/` — Zero-dependency Node 26 (`node:http` + `node:sqlite`) `/v1` metadata & collaboration service, responsive `/v/:publicId` viewer, and `/harness.html` Phase 0 playback evaluator
- `Scripts/phase0_playback_probe.mjs` — Executable Phase 0 playback feasibility and zero-video-bandwidth verification script
- `Docs/` — Synchronized architecture, playback capability matrix, Google OAuth setup, API contracts, and security/cost documentation

---

## Local Development, Build & Test Instructions

### Prerequisites
- macOS 26.0 or macOS 27.0+ (verified on **macOS 27.2.1** with **Xcode 27.2** and **Swift 6.4.2**)
- [Rust with Cargo](https://rust-lang.org/tools/install/), version 1.85 or newer. For a universal Xcode build, install both `aarch64-apple-darwin` and `x86_64-apple-darwin` targets through Rustup.
- Node.js 22.5+ (verified on **Node v26.13.1** with built-in `node:sqlite` and `node:test`)

### 1. Build & Test Native macOS Modules (SwiftPM)
```bash
cargo test --manifest-path Core/Cargo.toml --locked --offline
./Scripts/build-rust-core.sh
swift build --package-path .
swift test --package-path .
```

### 2. Build Native `Oryn.app` Bundle via Xcode
```bash
xcodebuild -project Oryn.xcodeproj -scheme Oryn -configuration Debug build
```
Or open `Oryn.xcodeproj` directly in Xcode and press **Run (`⌘R`)**. Xcode builds the Rust archive as part of the target. The script discovers Cargo on `PATH` or in Rustup's default location. Set `ORYN_CARGO` when using a custom installation.

### 3. Run the Metadata & Branded Viewing Companion Service
```bash
cd Backend
npm start
# Listens on http://127.0.0.1:8787
# Branded share links: http://127.0.0.1:8787/v/<publicId>
# Phase 0 Playback Harness: http://127.0.0.1:8787/harness.html
```

### 4. Run Phase 0 Probe & Web/API Automated Tests
```bash
node Scripts/phase0_playback_probe.mjs
npm --prefix Backend test
```

---

## Default Global Keyboard Shortcuts
- **`⌘⇧R`** — Start / Stop screen recording
- **`⌘⇧P`** — Pause / Resume active recording
- **`⌘⇧K`** — Open recording configuration panel
- **`⌘⇧L`** — Copy latest branded share link

## Give an AI a Recording

1. Open a recording in the Oryn library. Keep its Mac copy and share it with **Anyone with the Link**.
2. Select **Create & Copy AI Link…** in the sharing card. Oryn extracts up to 24 screenshots and includes any available on-device speech transcript.
3. Connect a Streamable HTTP MCP client to `<Oryn Worker URL>/mcp` once. Paste the full AI link into the chat with the task, for example “Look at this recording, explain the login error, and fix it in the project.”

`read_recording` returns timestamped transcript entries and a list of sampled screenshots. `view_recording_frames` delivers the selected screenshots to clients that display MCP images. The assistant uses its existing workspace and tools to carry out the task.

Anyone holding the full AI link can read its published context. **Disable AI Link** removes that access. Creating a new AI link, revoking or rotating the share, making it private or restricted, or changing the recording version also invalidates the previous AI link. The video itself stays in the existing storage flow.

The MCP endpoint requires the Cloudflare Worker and D1 migration `0002_ai_context.sql`. The standalone Node companion still serves the standard sharing API.

---

## Google Drive OAuth Integration (Bring Your Own Storage)
- **Embedded macOS Desktop Client ID**: Configured in `Oryn.xcodeproj` (`GOOGLE_OAUTH_MACOS_CLIENT_ID = 390306369936-u0usbeon4o6uitd2t6hjl6bfnu9tk3tk.apps.googleusercontent.com`) and `App/Info.plist` (`OrynGoogleOAuthClientID`) via `OAuthClientConfiguration`—with zero `.env` files and zero manual Client ID input fields in the UI.
- **One-Click PKCE Flow (`drive.file` Only)**: Clicking **Connect Google Drive** starts an ephemeral `http://127.0.0.1:<port>` loopback listener, opens the system browser with PKCE `S256` and `state` validation, requests **`https://www.googleapis.com/auth/drive.file` only**, stores tokens in **macOS Keychain**, creates/reuses `Oryn Recordings`, and handles both 1-hour `access_token` refreshes and 7-day Google OAuth **Testing** `refresh_token` expirations (`invalid_grant`).
- **Google Desktop Client Secret**: The configured Oryn macOS client needs its matching secret for Google's token endpoint. Set `GOOGLE_OAUTH_MACOS_CLIENT_SECRET` in the local Xcode configuration at `App/GoogleOAuth.local.xcconfig`.
- **Windows Readiness**: `OAuthClientConfiguration` includes a separate `windowsClient` (`GOOGLE_OAUTH_WINDOWS_CLIENT_ID`) ready for a future native Windows build.

See [Docs/GOOGLE_DRIVE_AND_OAUTH_SETUP.md](Docs/GOOGLE_DRIVE_AND_OAUTH_SETUP.md) and [Docs/PLAYBACK_CAPABILITY_MATRIX.md](Docs/PLAYBACK_CAPABILITY_MATRIX.md) for full details.
