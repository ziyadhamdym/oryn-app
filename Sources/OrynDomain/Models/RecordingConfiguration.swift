import Foundation

/// Normalized rectangle in `[0.0, 1.0]` coordinates.
public struct NormalizedRect: Sendable, Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
        self.width = min(max(width, 0.0), 1.0 - self.x)
        self.height = min(max(height, 0.0), 1.0 - self.y)
    }

    public static let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
}

public enum CaptureSourceSelection: Sendable, Codable, Equatable, Hashable {
    case entireDisplay(displayID: UInt32, displayName: String, width: Int, height: Int)
    case window(windowID: UInt32, windowTitle: String, bundleIdentifier: String, appName: String)
    case application(bundleIdentifier: String, appName: String, displayID: UInt32)
    case customRegion(displayID: UInt32, displayName: String, normalizedRect: NormalizedRect, pixelWidth: Int, pixelHeight: Int)

    public var summaryLabel: String {
        switch self {
        case .entireDisplay(_, let name, let w, let h):
            return "\(name) (\(w)×\(h))"
        case .window(_, let title, _, let appName):
            return title.isEmpty ? appName : "\(appName) — \(title)"
        case .application(_, let appName, _):
            return "App: \(appName)"
        case .customRegion(_, let name, _, let w, let h):
            return "Region on \(name) (\(w)×\(h))"
        }
    }
}

public enum VideoQualityPreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case p720 = "720p"
    case p1080 = "1080p"
    case native = "native"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .p720: return "720p HD"
        case .p1080: return "1080p Full HD"
        case .native: return "Native Retina"
        }
    }

    public var maxVerticalPixels: Int? {
        switch self {
        case .p720: return 720
        case .p1080: return 1080
        case .native: return nil
        }
    }

    /// Target H.264 hardware encoder bitrate in bits per second.
    public func targetBitrate(frameRate: Int) -> Int {
        let fpsMultiplier = frameRate >= 60 ? 1.45 : 1.0
        switch self {
        case .p720:
            return Int(4_500_000.0 * fpsMultiplier)
        case .p1080:
            return Int(8_500_000.0 * fpsMultiplier)
        case .native:
            return Int(16_000_000.0 * fpsMultiplier)
        }
    }

    public func scaledDimensions(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(2, sourceWidth)
        let safeH = max(2, sourceHeight)
        guard let maxH = maxVerticalPixels, safeH > maxH else {
            // H.264 hardware encoders require even dimensions
            return (safeW - (safeW % 2), safeH - (safeH % 2))
        }
        let scale = Double(maxH) / Double(safeH)
        let scaledW = max(2, Int((Double(safeW) * scale).rounded()))
        let evenW = scaledW - (scaledW % 2)
        let evenH = maxH - (maxH % 2)
        return (evenW, evenH)
    }
}

public enum FrameRatePreset: Int, Sendable, Codable, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    public var id: Int { rawValue }
    public var displayName: String { "\(rawValue) FPS" }
}

public enum CountdownDuration: Int, Sendable, Codable, CaseIterable, Identifiable {
    case none = 0
    case threeSeconds = 3
    case fiveSeconds = 5

    public var id: Int { rawValue }
    public var displayName: String {
        rawValue == 0 ? "No Countdown" : "\(rawValue)s"
    }
}

public enum CameraOverlayShape: String, Sendable, Codable, CaseIterable, Identifiable {
    case circle
    case roundedRectangle

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .circle: return "Circle"
        case .roundedRectangle: return "Rounded Card"
        }
    }
}

public enum CameraOverlayPosition: String, Sendable, Codable, CaseIterable, Identifiable {
    case bottomLeft
    case bottomRight
    case topLeft
    case topRight

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .bottomLeft: return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        case .topLeft: return "Top Left"
        case .topRight: return "Top Right"
        }
    }
}

public struct CameraConfiguration: Sendable, Codable, Equatable {
    public var isEnabled: Bool
    public var deviceUniqueID: String?
    public var shape: CameraOverlayShape
    public var position: CameraOverlayPosition
    /// Width fraction of the recorded canvas (`0.12 ... 0.35`).
    public var relativeWidth: Double
    public var isMirrored: Bool

    public init(
        isEnabled: Bool = true,
        deviceUniqueID: String? = nil,
        shape: CameraOverlayShape = .roundedRectangle,
        position: CameraOverlayPosition = .bottomRight,
        relativeWidth: Double = 0.20,
        isMirrored: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.deviceUniqueID = deviceUniqueID
        self.shape = shape
        self.position = position
        self.relativeWidth = min(max(relativeWidth, 0.12), 0.35)
        self.isMirrored = isMirrored
    }
}

public struct AudioConfiguration: Sendable, Codable, Equatable {
    public var captureMicrophone: Bool
    public var microphoneDeviceUniqueID: String?
    public var captureSystemAudio: Bool
    public var isMicrophoneMuted: Bool

    public init(
        captureMicrophone: Bool = true,
        microphoneDeviceUniqueID: String? = nil,
        captureSystemAudio: Bool = true,
        isMicrophoneMuted: Bool = false
    ) {
        self.captureMicrophone = captureMicrophone
        self.microphoneDeviceUniqueID = microphoneDeviceUniqueID
        self.captureSystemAudio = captureSystemAudio
        self.isMicrophoneMuted = isMicrophoneMuted
    }
}

public struct CursorEffectsConfiguration: Sendable, Codable, Equatable {
    public var showCursor: Bool
    public var highlightCursor: Bool
    public var showClickIndicators: Bool
    public var smoothPointerMotion: Bool
    public var enableAutoZoomOnClicks: Bool

    public init(
        showCursor: Bool = true,
        highlightCursor: Bool = false,
        showClickIndicators: Bool = true,
        smoothPointerMotion: Bool = false,
        enableAutoZoomOnClicks: Bool = false
    ) {
        self.showCursor = showCursor
        self.highlightCursor = highlightCursor
        self.showClickIndicators = showClickIndicators
        self.smoothPointerMotion = smoothPointerMotion
        self.enableAutoZoomOnClicks = enableAutoZoomOnClicks
    }
}

public struct PrivacyConfiguration: Sendable, Codable, Equatable {
    public var excludedApplicationBundleIDs: [String]
    public var excludedWindowIDs: [UInt32]
    public var blurredRegions: [NormalizedRect]
    public var excludeOwnFloatingControls: Bool

    public init(
        excludedApplicationBundleIDs: [String] = [],
        excludedWindowIDs: [UInt32] = [],
        blurredRegions: [NormalizedRect] = [],
        excludeOwnFloatingControls: Bool = true
    ) {
        self.excludedApplicationBundleIDs = excludedApplicationBundleIDs
        self.excludedWindowIDs = excludedWindowIDs
        self.blurredRegions = blurredRegions
        self.excludeOwnFloatingControls = excludeOwnFloatingControls
    }
}

/// Opt-in "Record the Past" rolling clip buffer duration. Disabled by default per privacy policy.
public enum RollingBufferDuration: Int, Sendable, Codable, CaseIterable, Identifiable {
    case disabled = 0
    case seconds15 = 15
    case seconds30 = 30
    case seconds60 = 60

    public var id: Int { rawValue }
    public var displayName: String {
        rawValue == 0 ? "Disabled (Default)" : "Last \(rawValue) Seconds"
    }
}

public enum AnnotationToolKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case pen
    case arrow
    case rectangle
    case circle
    case highlight
    case laserPointer

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .pen: return "Pen"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .circle: return "Ellipse"
        case .highlight: return "Highlighter"
        case .laserPointer: return "Laser"
        }
    }
}

public struct NormalizedPoint: Sendable, Codable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = min(max(x, 0.0), 1.0)
        self.y = min(max(y, 0.0), 1.0)
    }
}

public struct AnnotationStroke: Sendable, Codable, Equatable, Identifiable {
    public var id: UUID
    public var tool: AnnotationToolKind
    public var points: [NormalizedPoint]
    public var colorHex: String
    public var lineWidth: Double
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        tool: AnnotationToolKind,
        points: [NormalizedPoint],
        colorHex: String = "#FF3B30",
        lineWidth: Double = 4.0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.tool = tool
        self.points = points
        self.colorHex = colorHex
        self.lineWidth = lineWidth
        self.createdAt = createdAt
    }
}

public struct RecordingConfiguration: Sendable, Codable, Equatable {
    public var source: CaptureSourceSelection
    public var quality: VideoQualityPreset
    public var frameRate: FrameRatePreset
    public var countdown: CountdownDuration
    public var camera: CameraConfiguration
    public var audio: AudioConfiguration
    public var cursorEffects: CursorEffectsConfiguration
    public var privacy: PrivacyConfiguration
    public var destinationProvider: StorageProviderKind
    public var autoUploadWhenConnected: Bool
    public var defaultSharingVisibility: SharingVisibility

    public init(
        source: CaptureSourceSelection = .entireDisplay(displayID: 0, displayName: "Main Display", width: 1920, height: 1080),
        quality: VideoQualityPreset = .p1080,
        frameRate: FrameRatePreset = .fps60,
        countdown: CountdownDuration = .none,
        camera: CameraConfiguration = CameraConfiguration(),
        audio: AudioConfiguration = AudioConfiguration(),
        cursorEffects: CursorEffectsConfiguration = CursorEffectsConfiguration(),
        privacy: PrivacyConfiguration = PrivacyConfiguration(),
        destinationProvider: StorageProviderKind = .googleDrive,
        autoUploadWhenConnected: Bool = true,
        defaultSharingVisibility: SharingVisibility = .anyoneWithLink
    ) {
        self.source = source
        self.quality = quality
        self.frameRate = frameRate
        self.countdown = countdown
        self.camera = camera
        self.audio = audio
        self.cursorEffects = cursorEffects
        self.privacy = privacy
        self.destinationProvider = destinationProvider
        self.autoUploadWhenConnected = autoUploadWhenConnected
        self.defaultSharingVisibility = defaultSharingVisibility
    }
}

// MARK: - Global Keyboard Shortcut Models

/// Hardware-independent macOS Carbon virtual key code + modifier chord for global shortcuts.
public struct ShortcutKeyBinding: Sendable, Codable, Equatable, Hashable, Identifiable {
    public var keyCode: UInt32
    public var control: Bool
    public var option: Bool
    public var shift: Bool
    public var command: Bool

    public var id: String { "\(carbonModifiers)-\(keyCode)" }

    public init(
        keyCode: UInt32,
        control: Bool = false,
        option: Bool = false,
        shift: Bool = false,
        command: Bool = false
    ) {
        self.keyCode = keyCode
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
    }

    /// Carbon modifier flags (`controlKey = 0x1000`, `optionKey = 0x0800`, `shiftKey = 0x0200`, `cmdKey = 0x0100`).
    public var carbonModifiers: UInt32 {
        var mask: UInt32 = 0
        if control { mask |= 0x1000 }
        if option  { mask |= 0x0800 }
        if shift   { mask |= 0x0200 }
        if command { mask |= 0x0100 }
        return mask
    }

    public var keyTokens: [String] {
        var tokens: [String] = []
        if control { tokens.append("⌃") }
        if option  { tokens.append("⌥") }
        if shift   { tokens.append("⇧") }
        if command { tokens.append("⌘") }
        tokens.append(Self.keyLabel(for: keyCode))
        return tokens
    }

    public var displayString: String {
        keyTokens.joined()
    }

    /// Requires at least one of Control (⌃), Option (⌥), or Command (⌘) for normal keys so typing isn'thijacked;
    /// standalone Function keys (F1–F20) are always valid.
    public var isValidGlobalShortcut: Bool {
        guard Self.isSupportedKeyCode(keyCode) else { return false }
        if Self.isFunctionKey(keyCode) { return true }
        return control || option || command
    }

    /// Warns when a user selects a heavily-used macOS, browser, editor, or Arabic/English input switching shortcut.
    public var commonConflictWarning: String? {
        // Spotlight / Input Source switching (⌘Space, ⌃Space, ⌃⌥Space, ⌥Space)
        if keyCode == 0x31 {
            if command && !option && !control && !shift {
                return "⌘Space is used by macOS Spotlight."
            }
            if control && !command {
                return "⌃Space is used by macOS language / input switching."
            }
            if option && !command && !control && !shift {
                return "⌥Space is commonly used by Raycast / Alfred."
            }
        }
        // Standard Command-only shortcuts (⌘C, ⌘V, ⌘X, ⌘Z, ⌘A, ⌘S, ⌘Q, ⌘W, ⌘R, ⌘T, ⌘N, ⌘P, ⌘F, ⌘L, ⌘K)
        if command && !option && !control && !shift {
            let frequentCmdKeys: Set<UInt32> = [
                0x08, 0x09, 0x07, 0x06, 0x00, 0x01, 0x0C, 0x0D,
                0x0F, 0x11, 0x2D, 0x23, 0x03, 0x25, 0x28, 0x2B, 0x04, 0x2E
            ]
            if frequentCmdKeys.contains(keyCode) {
                return "\(displayString) is used frequently across macOS apps."
            }
        }
        // Common Command+Shift browser/IDE shortcuts (⌘⇧R = Hard Reload, ⌘⇧P = Command Palette, ⌘⇧3/4/5 = Screenshot)
        if command && shift && !option && !control {
            if keyCode == 0x0F {
                return "⌘⇧R is used by browsers for Hard Reload."
            }
            if keyCode == 0x23 {
                return "⌘⇧P is used by code editors for Command Palette."
            }
            if [0x14, 0x15, 0x17].contains(keyCode) {
                return "\(displayString) is used by macOS Screenshots."
            }
        }
        return nil
    }

    // MARK: - Easy, Conflict-Free Defaults (Option + Shift)
    // Easy one-hand chord on Mac keyboards, unused by macOS, browsers, IDEs, and Arabic/English switching.

    /// `⌥⇧R` — Primary shortcut to open Oryn / start & stop recording (`kVK_ANSI_R = 0x0F`).
    public static let defaultStartStop = ShortcutKeyBinding(keyCode: 0x0F, option: true, shift: true)
    /// `⌥⇧P` — Pause / resume active recording (`kVK_ANSI_P = 0x23`).
    public static let defaultPauseResume = ShortcutKeyBinding(keyCode: 0x23, option: true, shift: true)
    /// `⌥⇧O` — Show / hide Oryn recorder popup (`kVK_ANSI_O = 0x1F`).
    public static let defaultTogglePopup = ShortcutKeyBinding(keyCode: 0x1F, option: true, shift: true)
    /// `⌥⇧L` — Copy latest shared Oryn link (`kVK_ANSI_L = 0x25`).
    public static let defaultCopyLatestLink = ShortcutKeyBinding(keyCode: 0x25, option: true, shift: true)

    /// Curated easy, conflict-free presets the user can pick in a single click.
    public static let easyUnusedPresets: [(label: String, binding: ShortcutKeyBinding)] = [
        ("⌥⇧R (Recommended)", .defaultStartStop),
        ("⌃⌥R", ShortcutKeyBinding(keyCode: 0x0F, control: true, option: true)),
        ("⌥⇧S", ShortcutKeyBinding(keyCode: 0x01, option: true, shift: true)),
        ("⌃⇧R", ShortcutKeyBinding(keyCode: 0x0F, control: true, shift: true)),
        ("F8", ShortcutKeyBinding(keyCode: 0x64))
    ]

    public static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        functionKeyLabels[keyCode] != nil
    }

    public static func isModifierOnlyKeyCode(_ keyCode: UInt32) -> Bool {
        // Command, Shift, CapsLock, Option, Control, RightShift, RightOption, RightControl, Function/Globe
        [0x37, 0x36, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F].contains(keyCode)
    }

    public static func isSupportedKeyCode(_ keyCode: UInt32) -> Bool {
        !isModifierOnlyKeyCode(keyCode) && keyCode != 0x35 && keyLabels[keyCode] != nil
    }

    public static func keyLabel(for keyCode: UInt32) -> String {
        keyLabels[keyCode] ?? "Key\(keyCode)"
    }

    private static let functionKeyLabels: [UInt32: String] = [
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4",
        0x60: "F5", 0x61: "F6", 0x62: "F7", 0x64: "F8",
        0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
        0x69: "F13", 0x6B: "F14", 0x71: "F15", 0x6A: "F16",
        0x40: "F17", 0x4F: "F18", 0x50: "F19", 0x5A: "F20"
    ]

    private static let keyLabels: [UInt32: String] = {
        var map: [UInt32: String] = [
            0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H",
            0x05: "G", 0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V",
            0x0B: "B", 0x0C: "Q", 0x0D: "W", 0x0E: "E", 0x0F: "R",
            0x10: "Y", 0x11: "T", 0x12: "1", 0x13: "2", 0x14: "3",
            0x15: "4", 0x16: "6", 0x17: "5", 0x18: "=", 0x19: "9",
            0x1A: "7", 0x1B: "-", 0x1C: "8", 0x1D: "0", 0x1E: "]",
            0x1F: "O", 0x20: "U", 0x21: "[", 0x22: "I", 0x23: "P",
            0x25: "L", 0x26: "J", 0x27: "'", 0x28: "K", 0x29: ";",
            0x2A: "\\", 0x2B: ",", 0x2C: "/", 0x2D: "N", 0x2E: "M",
            0x2F: ".", 0x31: "Space", 0x32: "`",
            0x24: "↩", 0x30: "⇥",
            0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑"
        ]
        for (k, v) in functionKeyLabels {
            map[k] = v
        }
        return map
    }()
}

public struct ShortcutConfiguration: Sendable, Codable, Equatable {
    public var startStop: ShortcutKeyBinding?
    public var pauseResume: ShortcutKeyBinding?
    public var togglePopup: ShortcutKeyBinding?
    public var copyLatestLink: ShortcutKeyBinding?
    /// When false (default), pressing `startStop` while Oryn is hidden opens the recorder popup first,
    /// and pressing it again starts recording. When true, pressing `startStop` immediately begins recording.
    public var instantRecordOnShortcut: Bool

    public init(
        startStop: ShortcutKeyBinding? = .defaultStartStop,
        pauseResume: ShortcutKeyBinding? = .defaultPauseResume,
        togglePopup: ShortcutKeyBinding? = .defaultTogglePopup,
        copyLatestLink: ShortcutKeyBinding? = .defaultCopyLatestLink,
        instantRecordOnShortcut: Bool = false
    ) {
        self.startStop = startStop
        self.pauseResume = pauseResume
        self.togglePopup = togglePopup
        self.copyLatestLink = copyLatestLink
        self.instantRecordOnShortcut = instantRecordOnShortcut
    }
}
