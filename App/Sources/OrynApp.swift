import AppKit
import SwiftUI
#if canImport(OrynAppUI)
import OrynAppUI
import OrynDomain
#endif

@MainActor
public final class OrynAppDelegate: NSObject, NSApplicationDelegate {
    let coordinator = AppCoordinator()
    private var isInitialLaunchSettled = false
    private var statusItem: NSStatusItem?
    private var statusUpdateTimer: Timer?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor in
            await coordinator.bootstrap()
            configureMenuBarStatusItem()
            if !coordinator.preferences.hasCompletedOnboarding {
                coordinator.presentOnboardingWindow()
            } else {
                await coordinator.openRecordingSetup()
            }
            try? await Task.sleep(nanoseconds: 750_000_000)
            self.isInitialLaunchSettled = true
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard isInitialLaunchSettled else { return false }
        if !flag {
            Task { await coordinator.handleRunningAppActivation() }
        }
        return flag
    }

    public func applicationWillTerminate(_ notification: Notification) {
        statusUpdateTimer?.invalidate()
        statusUpdateTimer = nil
        Task { await coordinator.shutdown() }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // MARK: - Menu Bar Icon (Left-Click emerges Oryn from Dynamic Island; Right-Click opens quick menu)

    private func configureMenuBarStatusItem() {
        syncStatusItemState()
        statusUpdateTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncStatusItemState()
            }
        }
    }

    private func syncStatusItemState() {
        if coordinator.preferences.showMenuBarIcon {
            if statusItem == nil {
                let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
                if let button = item.button {
                    button.target = self
                    button.action = #selector(handleStatusBarClick(_:))
                    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
                    button.toolTip = "Oryn Recorder — Click to emerge from Dynamic Island (Right-click for options)"
                }
                self.statusItem = item
            }
            let iconName = coordinator.recordingStateMachine.state.isActiveSession ? "record.circle.fill" : "record.circle"
            if statusItem?.button?.image?.name() != iconName {
                let img = NSImage(systemSymbolName: iconName, accessibilityDescription: coordinator.identity.productName)
                img?.isTemplate = !coordinator.recordingStateMachine.state.isActiveSession
                statusItem?.button?.image = img
            }
        } else if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
    }

    @objc private func handleStatusBarClick(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            presentStatusContextMenu()
        } else {
            Task { await coordinator.toggleDynamicIslandPanel() }
        }
    }

    private func presentStatusContextMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let toggleItem = NSMenuItem(title: "Show / Hide Oryn (Dynamic Island)", action: #selector(menuToggleIsland), keyEquivalent: "")
        toggleItem.target = self
        menu.addItem(toggleItem)

        let snapItem = NSMenuItem(title: "Snap Back to Dynamic Island", action: #selector(menuSnapIsland), keyEquivalent: "")
        snapItem.target = self
        menu.addItem(snapItem)

        let shareVisItem = NSMenuItem(title: "Show Oryn in Screen Share", action: #selector(menuToggleScreenShareVisibility), keyEquivalent: "")
        shareVisItem.target = self
        shareVisItem.state = coordinator.showOrynInScreenShare ? .on : .off
        menu.addItem(shareVisItem)

        let studioItem = NSMenuItem(title: "Open Oryn Library", action: #selector(menuOpenLibrary), keyEquivalent: "")
        studioItem.target = self
        menu.addItem(studioItem)

        menu.addItem(.separator())

        let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(menuCheckUpdates), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        let copyLinkItem = NSMenuItem(title: "Copy App Download Link", action: #selector(menuCopyDownloadLink), keyEquivalent: "")
        copyLinkItem.target = self
        menu.addItem(copyLinkItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Quit Oryn", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func menuToggleIsland() {
        Task { await coordinator.toggleDynamicIslandPanel() }
    }

    @objc private func menuSnapIsland() {
        coordinator.panelController.snapActivePanelToDynamicIsland()
    }

    @objc private func menuToggleScreenShareVisibility() {
        coordinator.showOrynInScreenShare.toggle()
    }

    @objc private func menuOpenLibrary() {
        coordinator.openFullLibraryWindow()
    }

    @objc private func menuCheckUpdates() {
        Task { await coordinator.checkForUpdates(userInitiated: true) }
    }

    @objc private func menuCopyDownloadLink() {
        coordinator.copyAppDownloadLink()
    }

    @objc private func menuQuit() {
        NSApplication.shared.terminate(nil)
    }
}

@main
public struct OrynApp: App {
    @NSApplicationDelegateAdaptor(OrynAppDelegate.self) private var appDelegate
    private var coordinator: AppCoordinator { appDelegate.coordinator }

    public init() {}

    public var body: some Scene {
        Window("Oryn Library", id: "main-workspace") {
            MainWorkspaceView(coordinator: coordinator)
                .preferredColorScheme(resolvedColorScheme)
        }
        .defaultSize(width: 1120, height: 740)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    Task { await coordinator.checkForUpdates(userInitiated: true) }
                }
                Button("Copy App Download Link") {
                    coordinator.copyAppDownloadLink()
                }
            }
        }

        Settings {
            SettingsView(coordinator: coordinator)
                .preferredColorScheme(resolvedColorScheme)
        }
    }

    private var resolvedColorScheme: ColorScheme? {
        switch coordinator.preferences.appearanceMode {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
