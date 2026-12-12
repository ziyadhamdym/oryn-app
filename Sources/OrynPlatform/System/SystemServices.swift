import AppKit
import Carbon
import Foundation
import QuartzCore
import SwiftUI
@preconcurrency import UserNotifications
#if canImport(OrynDomain)
import OrynDomain
#endif

public enum GlobalShortcutAction: UInt32, Sendable, CaseIterable {
    case toggleRecording = 1
    case pauseResume = 2
    case toggleControlsHUD = 3
    case copyLatestLink = 4
}

/// Registers system-wide macOS keyboard shortcuts using Carbon `RegisterEventHotKey`
/// (requires zero Accessibility / Input Monitoring permissions!).
@MainActor
public final class GlobalShortcutManager {
    public static let shared = GlobalShortcutManager()
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandlerRef: EventHandlerRef?
    private var activeConfiguration = ShortcutConfiguration()
    private var isCaptureSuspended = false
    public private(set) var failedActions: Set<GlobalShortcutAction> = []
    public var onActionTriggered: ((GlobalShortcutAction) -> Void)?

    private init() {}

    public func registerDefaultShortcuts() {
        apply(configuration: ShortcutConfiguration())
    }

    public func apply(configuration: ShortcutConfiguration) {
        activeConfiguration = configuration
        guard !isCaptureSuspended else { return }
        rebindCurrentConfiguration()
    }

    /// Temporarily suspends registered global hotkeys while the user is recording a new key combo
    /// so pressing an already-bound shortcut captures the keystroke instead of triggering the action.
    public func setShortcutCaptureActive(_ capturing: Bool) {
        guard isCaptureSuspended != capturing else { return }
        isCaptureSuspended = capturing
        if capturing {
            unregisterHotKeysOnly()
        } else {
            rebindCurrentConfiguration()
        }
    }

    private func rebindCurrentConfiguration() {
        unregisterAll()
        failedActions.removeAll()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                if err == noErr, let action = GlobalShortcutAction(rawValue: hotKeyID.id) {
                    Task { @MainActor in
                        GlobalShortcutManager.shared.onActionTriggered?(action)
                    }
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &eventHandlerRef
        )
        guard status == noErr else { return }

        if let binding = activeConfiguration.startStop {
            registerKey(action: .toggleRecording, binding: binding)
        }
        if let binding = activeConfiguration.pauseResume {
            registerKey(action: .pauseResume, binding: binding)
        }
        if let binding = activeConfiguration.toggleControlsHUD {
            registerKey(action: .toggleControlsHUD, binding: binding)
        }
        if let binding = activeConfiguration.copyLatestLink {
            registerKey(action: .copyLatestLink, binding: binding)
        }
    }

    private func unregisterHotKeysOnly() {
        for ref in hotKeyRefs {
            if let ref { UnregisterEventHotKey(ref) }
        }
        hotKeyRefs.removeAll()
    }

    public func unregisterAll() {
        unregisterHotKeysOnly()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }

    private func registerKey(action: GlobalShortcutAction, binding: ShortcutKeyBinding) {
        guard binding.isValidGlobalShortcut else { return }
        let hotKeyID = EventHotKeyID(signature: OSType(0x4F52594E), id: action.rawValue) // 'ORYN'
        var ref: EventHotKeyRef?
        let rc = RegisterEventHotKey(binding.keyCode, binding.carbonModifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        if rc == noErr {
            hotKeyRefs.append(ref)
        } else {
            failedActions.insert(action)
        }
    }
}

private extension ShortcutConfiguration {
    var toggleControlsHUD: ShortcutKeyBinding? { togglePopup }
}

/// Safe native macOS notification delivery via `UNUserNotificationCenter`.
/// Guards `Bundle.main.bundleIdentifier` so launching via CLI/tests outside an `.app` bundle never throws an NSException.
public final class NotificationService: Sendable {
    public init() {}

    public func postNotification(title: String, body: String) {
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.bundleIdentifier != nil else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            center.add(request)
        }
    }
}

public struct DynamicIslandMetrics: Sendable, Equatable {
    public var hasHardwareNotch: Bool
    public var notchWidth: CGFloat
    public var reservedTopHeight: CGFloat

    public init(hasHardwareNotch: Bool = true, notchWidth: CGFloat = 192, reservedTopHeight: CGFloat = 36) {
        self.hasHardwareNotch = hasHardwareNotch
        self.notchWidth = notchWidth
        self.reservedTopHeight = reservedTopHeight
    }

    @MainActor
    public static func current(for screen: NSScreen? = NSScreen.main) -> DynamicIslandMetrics {
        guard let screen else { return DynamicIslandMetrics() }
        let safeTop = screen.safeAreaInsets.top
        if safeTop > 0 {
            let leftW = screen.auxiliaryTopLeftArea?.width ?? 0
            let rightW = screen.auxiliaryTopRightArea?.width ?? 0
            let computedNotchW: CGFloat
            if leftW > 0, rightW > 0 {
                computedNotchW = max(164, min(260, screen.frame.width - leftW - rightW))
            } else {
                computedNotchW = 192
            }
            return DynamicIslandMetrics(
                hasHardwareNotch: true,
                notchWidth: computedNotchW,
                reservedTopHeight: max(24, safeTop - 4)
            )
        } else {
            let menuBarH = max(24, screen.frame.maxY - screen.visibleFrame.maxY)
            return DynamicIslandMetrics(
                hasHardwareNotch: false,
                notchWidth: 184,
                reservedTopHeight: max(20, menuBarH - 2)
            )
        }
    }
}

/// Hosting view that disables macOS Notch safe-area insets so the Dynamic Island shape sits 100% flush with `screen.frame.maxY`.
public final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    public required init(rootView: Content) {
        super.init(rootView: rootView)
        self.safeAreaRegions = []
    }

    @available(*, unavailable)
    @MainActor @objc dynamic required init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override var safeAreaInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
    }

    public override var mouseDownCanMoveWindow: Bool { true }
}

private final class DraggableIslandPanel: NSPanel {
    var onDirectDragMoved: (() -> Void)?
    var onDirectDragEnded: (() -> Void)?
    var onHeaderDoubleClicked: (() -> Void)?

    private var mouseDownScreenPoint: NSPoint?
    private var mouseDownWindowOrigin: NSPoint?
    private var isTrackingDirectDrag = false

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// Allow sitting flush against the physical top screen edge (`screen.frame.maxY`) over the Notch / Menu Bar,
    /// while also allowing free dragging anywhere across displays without macOS forcing it below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        guard let screen = screen ?? self.screen ?? NSScreen.main else { return frameRect }
        let bounds = screen.frame
        var rect = frameRect
        let minVisible: CGFloat = 64
        if rect.maxX < bounds.minX + minVisible { rect.origin.x = bounds.minX + minVisible - rect.width }
        if rect.minX > bounds.maxX - minVisible { rect.origin.x = bounds.maxX - minVisible }
        if rect.maxY < bounds.minY + minVisible { rect.origin.y = bounds.minY + minVisible - rect.height }
        if rect.maxY > bounds.maxY { rect.origin.y = bounds.maxY - rect.height }
        return rect
    }

    /// Direct window-level drag tracking so the user can grab Oryn from anywhere and move it smoothly
    /// (even when docked over the Notch/Menu Bar or running as a non-activating HUD during recording),
    /// while preserving instant normal clicks on all SwiftUI buttons and menus.
    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.clickCount == 2 {
                let locInWin = event.locationInWindow
                if locInWin.y >= (frame.height - 38) {
                    mouseDownScreenPoint = nil
                    mouseDownWindowOrigin = nil
                    isTrackingDirectDrag = false
                    onHeaderDoubleClicked?()
                    return
                }
            }
            mouseDownScreenPoint = NSEvent.mouseLocation
            mouseDownWindowOrigin = frame.origin
            isTrackingDirectDrag = false
            super.sendEvent(event)

        case .leftMouseDragged:
            guard let startScreen = mouseDownScreenPoint,
                  let startOrigin = mouseDownWindowOrigin else {
                super.sendEvent(event)
                return
            }
            let currentScreen = NSEvent.mouseLocation
            let dx = currentScreen.x - startScreen.x
            let dy = currentScreen.y - startScreen.y
            if !isTrackingDirectDrag && hypot(dx, dy) >= 3.0 {
                isTrackingDirectDrag = true
            }
            if isTrackingDirectDrag {
                let proposed = NSRect(
                    origin: NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy),
                    size: frame.size
                )
                let constrained = constrainFrameRect(proposed, to: screen)
                setFrameOrigin(constrained.origin)
                onDirectDragMoved?()
                return
            }
            super.sendEvent(event)

        case .leftMouseUp:
            let wasDragging = isTrackingDirectDrag
            mouseDownScreenPoint = nil
            mouseDownWindowOrigin = nil
            isTrackingDirectDrag = false

            if wasDragging {
                // Release any pressed SwiftUI button state outside bounds so dragging never triggers an accidental click
                if let cancelUp = NSEvent.mouseEvent(
                    with: .leftMouseUp,
                    location: NSPoint(x: -500, y: -500),
                    modifierFlags: event.modifierFlags,
                    timestamp: event.timestamp,
                    windowNumber: windowNumber,
                    context: nil,
                    eventNumber: event.eventNumber,
                    clickCount: 0,
                    pressure: 0
                ) {
                    super.sendEvent(cancelUp)
                }
                onDirectDragEnded?()
                return
            }
            super.sendEvent(event)

        default:
            super.sendEvent(event)
        }
    }
}

/// Non-activating floating macOS `NSPanel` host that emerges from the MacBook Dynamic Island / Notch
/// (reserving dedicated space for the Dynamic Island while docked) and supports free drag-and-drop anywhere.
@MainActor
public final class FloatingPanelController: NSObject, NSWindowDelegate {
    private var setupPanel: NSPanel?
    private var hudPanel: NSPanel?
    private var annotationPanel: NSPanel?
    private var mouseUpMonitor: Any?
    private var isUserDraggingPanel = false
    private var customDetachedTopLeft: NSPoint?

    public private(set) var isDockedToDynamicIsland: Bool = true
    public private(set) var isVisibleInScreenShare: Bool = false
    public private(set) var islandMetrics: DynamicIslandMetrics = .current()
    public var onSetupVisibilityChanged: ((Bool) -> Void)?
    public var onDockingStateChanged: ((Bool, DynamicIslandMetrics) -> Void)?

    private var islandWindowLevel: NSWindow.Level {
        NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)) + 2)
    }

    public override init() {
        super.init()
        installDragEndMonitor()
    }

    /// Dynamically toggles whether Oryn's floating windows appear in Screen Share (Zoom, Meet, Discord, etc.)
    /// and screen captures (`.readOnly`) or stay completely invisible to viewers (`.none`).
    public func setVisibleInScreenShare(_ visible: Bool) {
        isVisibleInScreenShare = visible
        let mode: NSWindow.SharingType = visible ? .readOnly : .none
        setupPanel?.sharingType = mode
        hudPanel?.sharingType = mode
        annotationPanel?.sharingType = mode
    }

    public var activeControlWindowNumbers: [Int] {
        [setupPanel?.windowNumber, hudPanel?.windowNumber, annotationPanel?.windowNumber].compactMap { $0 }
    }

    public var isSetupVisible: Bool { setupPanel?.isVisible == true }
    public var isHUDVisible: Bool { hudPanel?.isVisible == true }

    private func targetScreen(for panel: NSPanel? = nil) -> NSScreen? {
        if let s = panel?.screen { return s }
        let mouseLoc = NSEvent.mouseLocation
        if let hovered = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) {
            return hovered
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func refreshMetrics(for screen: NSScreen?) {
        let updated = DynamicIslandMetrics.current(for: screen)
        if updated != islandMetrics {
            islandMetrics = updated
            onDockingStateChanged?(isDockedToDynamicIsland, updated)
        }
    }

    public func snapActivePanelToDynamicIsland() {
        let activePanel = (setupPanel?.isVisible == true ? setupPanel : nil)
            ?? (hudPanel?.isVisible == true ? hudPanel : nil)
        guard let panel = activePanel, let screen = targetScreen(for: panel) else { return }
        customDetachedTopLeft = nil
        setDockedState(true, for: screen)
        panel.contentView?.layoutSubtreeIfNeeded()
        let size = resolvedContentSize(for: panel)
        let dest = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.frame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.24
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
            panel.animator().setFrame(dest, display: true)
        }
    }

    public func showSetup<Content: NSView>(contentView: Content) {
        let screen = targetScreen(for: setupPanel)
        refreshMetrics(for: screen)

        if let setupPanel {
            let oldMidX = setupPanel.frame.midX
            let oldMaxY = setupPanel.frame.maxY
            setupPanel.contentView = contentView
            contentView.layoutSubtreeIfNeeded()
            let newSize = resolvedContentSize(for: setupPanel)
            if setupPanel.isVisible {
                let targetMaxY = isDockedToDynamicIsland ? (screen?.frame.maxY ?? oldMaxY) : oldMaxY
                let targetMidX = isDockedToDynamicIsland ? (screen?.frame.midX ?? oldMidX) : oldMidX
                setupPanel.setFrame(
                    NSRect(
                        x: targetMidX - newSize.width / 2,
                        y: targetMaxY - newSize.height,
                        width: newSize.width,
                        height: newSize.height
                    ),
                    display: true
                )
                NSApp.activate()
                setupPanel.makeKeyAndOrderFront(nil)
                onSetupVisibilityChanged?(true)
                return
            }
        }

        // Always emerge freshly from the Dynamic Island when opening the recorder setup
        customDetachedTopLeft = nil
        setDockedState(true, for: screen)

        let panel = makeIslandPanel(title: "Oryn Recorder", nonActivating: false)
        panel.contentView = contentView
        contentView.layoutSubtreeIfNeeded()
        let finalSize = resolvedContentSize(for: panel)

        setupPanel = panel
        NSApp.activate()

        if let screen {
            let startW = min(finalSize.width, max(160, islandMetrics.notchWidth))
            let startH = max(28, islandMetrics.reservedTopHeight)
            let startFrame = NSRect(
                x: screen.frame.midX - startW / 2,
                y: screen.frame.maxY - startH,
                width: startW,
                height: startH
            )
            let finalFrame = NSRect(
                x: screen.frame.midX - finalSize.width / 2,
                y: screen.frame.maxY - finalSize.height,
                width: finalSize.width,
                height: finalSize.height
            )
            panel.alphaValue = 0.25
            panel.setFrame(startFrame, display: false)
            panel.makeKeyAndOrderFront(nil)
            onSetupVisibilityChanged?(true)

            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.89, 0.28, 1.0)
                panel.animator().setFrame(finalFrame, display: true)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.setContentSize(finalSize)
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            onSetupVisibilityChanged?(true)
        }
    }

    public func updateSetupSizeIfNeeded() {
        guard let setupPanel, let contentView = setupPanel.contentView else { return }
        contentView.layoutSubtreeIfNeeded()
        let target = contentView.fittingSize
        guard target.width > 10, target.height > 10 else { return }
        let screen = targetScreen(for: setupPanel)
        let anchorMaxY = isDockedToDynamicIsland ? (screen?.frame.maxY ?? setupPanel.frame.maxY) : setupPanel.frame.maxY
        let anchorMidX = isDockedToDynamicIsland ? (screen?.frame.midX ?? setupPanel.frame.midX) : setupPanel.frame.midX
        setupPanel.setFrame(
            NSRect(
                x: anchorMidX - target.width / 2,
                y: anchorMaxY - target.height,
                width: target.width,
                height: target.height
            ),
            display: true
        )
    }

    public func hideSetup() {
        guard let panel = setupPanel else { return }
        let wasVisible = panel.isVisible
        // Preserve user's dragged position if they moved the setup panel before starting recording
        if !isDockedToDynamicIsland {
            customDetachedTopLeft = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
        }
        setupPanel = nil
        if wasVisible, isDockedToDynamicIsland, let screen = targetScreen(for: panel) {
            let endW = max(160, islandMetrics.notchWidth)
            let endH = max(24, islandMetrics.reservedTopHeight)
            let collapseFrame = NSRect(
                x: screen.frame.midX - endW / 2,
                y: screen.frame.maxY - endH,
                width: endW,
                height: endH
            )
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(collapseFrame, display: true)
                panel.animator().alphaValue = 0.0
            } completionHandler: {
                Task { @MainActor in
                    panel.orderOut(nil)
                }
            }
        } else {
            panel.orderOut(nil)
        }
        if wasVisible {
            onSetupVisibilityChanged?(false)
        }
    }

    public func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSPanel, win === setupPanel {
            setupPanel = nil
            onSetupVisibilityChanged?(false)
        }
    }

    public func windowDidMove(_ notification: Notification) {
        guard let win = notification.object as? NSPanel,
              win === setupPanel || win === hudPanel else { return }
        // Detect live user mouse drag (left mouse button pressed)
        if (NSEvent.pressedMouseButtons & 1) != 0 {
            isUserDraggingPanel = true
            customDetachedTopLeft = NSPoint(x: win.frame.midX, y: win.frame.maxY)
        }
    }

    public func showFloatingHUD<Content: NSView>(contentView: Content) {
        let panel: NSPanel
        let wasAlreadyVisible = hudPanel?.isVisible == true
        let existingMidX = hudPanel?.frame.midX
        let existingMaxY = hudPanel?.frame.maxY

        if let existing = hudPanel {
            panel = existing
        } else {
            let created = makeIslandPanel(title: "Oryn Recording Controls", nonActivating: true)
            self.hudPanel = created
            panel = created
        }

        let screen = targetScreen(for: panel)
        refreshMetrics(for: screen)
        panel.contentView = contentView
        contentView.layoutSubtreeIfNeeded()
        let targetSize = resolvedContentSize(for: panel)

        if wasAlreadyVisible, let existingMidX, let existingMaxY {
            let anchorMaxY = isDockedToDynamicIsland ? (screen?.frame.maxY ?? existingMaxY) : existingMaxY
            let anchorMidX = isDockedToDynamicIsland ? (screen?.frame.midX ?? existingMidX) : existingMidX
            panel.setFrame(
                NSRect(
                    x: anchorMidX - targetSize.width / 2,
                    y: anchorMaxY - targetSize.height,
                    width: targetSize.width,
                    height: targetSize.height
                ),
                display: true
            )
        } else if !isDockedToDynamicIsland, let custom = customDetachedTopLeft {
            panel.setFrame(
                NSRect(
                    x: custom.x - targetSize.width / 2,
                    y: custom.y - targetSize.height,
                    width: targetSize.width,
                    height: targetSize.height
                ),
                display: true
            )
        } else if let screen {
            setDockedState(true, for: screen)
            contentView.layoutSubtreeIfNeeded()
            let dockedSize = resolvedContentSize(for: panel)
            panel.setFrame(
                NSRect(
                    x: screen.frame.midX - dockedSize.width / 2,
                    y: screen.frame.maxY - dockedSize.height,
                    width: dockedSize.width,
                    height: dockedSize.height
                ),
                display: true
            )
        }
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
    }

    public func hideFloatingHUD() {
        hudPanel?.orderOut(nil)
        customDetachedTopLeft = nil
    }

    // MARK: - Private Island Helpers

    private func makeIslandPanel(title: String, nonActivating: Bool) -> NSPanel {
        let mask: NSWindow.StyleMask = nonActivating ? [.nonactivatingPanel, .borderless] : [.borderless]
        let activeScreen = targetScreen()
        let panel = DraggableIslandPanel(
            contentRect: NSRect(x: 0, y: 0, width: 436, height: 210),
            styleMask: mask,
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        // Keep isFloatingPanel = false & hasShadow = false so macOS SkyLight / Liquid Glass never applies
        // HUD tinting or Dark Mode's automatic gray 1px window rim around the pitch-black Dynamic Island.
        panel.isFloatingPanel = false
        panel.level = islandWindowLevel
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.colorSpace = activeScreen?.colorSpace ?? .displayP3
        panel.sharingType = isVisibleInScreenShare ? .readOnly : .none
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.onDirectDragMoved = { [weak self, weak panel] in
            guard let self, let panel else { return }
            self.isUserDraggingPanel = true
            self.customDetachedTopLeft = NSPoint(x: panel.frame.midX, y: panel.frame.maxY)
        }
        panel.onDirectDragEnded = { [weak self] in
            self?.handleDragEndedIfNeeded()
        }
        panel.onHeaderDoubleClicked = { [weak self] in
            self?.snapActivePanelToDynamicIsland()
        }
        return panel
    }

    private func resolvedContentSize(for panel: NSPanel) -> NSSize {
        let fitting = panel.contentView?.fittingSize ?? NSSize(width: 392, height: 176)
        return NSSize(width: max(200, fitting.width), height: max(80, fitting.height))
    }

    private func setDockedState(_ docked: Bool, for screen: NSScreen?) {
        if let screen {
            setupPanel?.colorSpace = screen.colorSpace ?? .displayP3
            hudPanel?.colorSpace = screen.colorSpace ?? .displayP3
        }
        let metrics = DynamicIslandMetrics.current(for: screen)
        let changed = (docked != isDockedToDynamicIsland) || (metrics != islandMetrics)
        isDockedToDynamicIsland = docked
        islandMetrics = metrics
        if changed {
            onDockingStateChanged?(docked, metrics)
        }
    }

    private func installDragEndMonitor() {
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleDragEndedIfNeeded()
            }
            return event
        }
    }

    private func handleDragEndedIfNeeded() {
        guard isUserDraggingPanel else { return }
        isUserDraggingPanel = false

        let activePanel = (setupPanel?.isVisible == true ? setupPanel : nil)
            ?? (hudPanel?.isVisible == true ? hudPanel : nil)
        guard let panel = activePanel, let screen = targetScreen(for: panel) else { return }

        let nearTopEdge = panel.frame.maxY >= (screen.frame.maxY - 32)
        let nearHorizontalCenter = abs(panel.frame.midX - screen.frame.midX) <= 135

        if nearTopEdge && nearHorizontalCenter {
            // Magnetically snap back onto the Dynamic Island!
            customDetachedTopLeft = nil
            setDockedState(true, for: screen)
            panel.contentView?.layoutSubtreeIfNeeded()
            let newSize = resolvedContentSize(for: panel)
            let snapFrame = NSRect(
                x: screen.frame.midX - newSize.width / 2,
                y: screen.frame.maxY - newSize.height,
                width: newSize.width,
                height: newSize.height
            )
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1.0)
                panel.animator().setFrame(snapFrame, display: true)
            }
        } else {
            // Keep exact user-dropped visual position (anchoring minY so bottom/body doesn't jump when top notch pocket collapses)
            let droppedMidX = panel.frame.midX
            let droppedMinY = panel.frame.minY
            setDockedState(false, for: screen)
            panel.contentView?.layoutSubtreeIfNeeded()
            let newSize = resolvedContentSize(for: panel)
            let settledFrame = NSRect(
                x: droppedMidX - newSize.width / 2,
                y: droppedMinY,
                width: newSize.width,
                height: newSize.height
            )
            panel.setFrame(settledFrame, display: true)
            customDetachedTopLeft = NSPoint(x: settledFrame.midX, y: settledFrame.maxY)
        }
    }

    public func showAnnotationOverlay<Content: NSView>(on screenFrame: CGRect, interactive: Bool, contentView: Content) {
        let panel: NSPanel
        if let existing = annotationPanel {
            panel = existing
        } else {
            let created = NSPanel(
                contentRect: screenFrame,
                styleMask: [.nonactivatingPanel, .borderless],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.level = .floating
            created.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            created.isOpaque = false
            created.backgroundColor = .clear
            created.hasShadow = false
            created.sharingType = isVisibleInScreenShare ? .readOnly : .none
            self.annotationPanel = created
            panel = created
        }
        panel.setFrame(screenFrame, display: true)
        panel.ignoresMouseEvents = !interactive
        panel.contentView = contentView
        panel.orderFrontRegardless()
    }

    public func hideAnnotationOverlay() {
        annotationPanel?.orderOut(nil)
    }
}
