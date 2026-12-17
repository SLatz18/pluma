import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var serviceProvider: RewriteServiceProvider?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let provider = RewriteServiceProvider()
        serviceProvider = provider
        NSApp.servicesProvider = provider
        NSUpdateDynamicServices()

        // Started here, not as a `@StateObject`, for the reason in the repo's
        // toolchain notes: `@StateObject(wrappedValue:)` autoclosures are lazy,
        // so a controller with no view referencing it would never be built and
        // the hotkey would never register. Mirrors
        // `CapsLockExpander.shared.startMonitoring()`.
        //
        // Skipped in a test host for the same reason the expander is: the unit
        // test bundle is hosted by this app, so `xcodebuild test` would
        // otherwise register ⌃⌥⌘4 in a second process and fight the running
        // instance for the chord. Every other controller is a lazy
        // `@StateObject` that never gets built without a window, so this
        // singleton is the only hotkey owner that would reach a test host.
        if !PlumaApp.isRunningTests {
            ClipboardHistoryController.shared.start()
        }

        // Dock presence follows window visibility: LSUIElement starts us as an
        // accessory (menu bar only), a key window upgrades to .regular, and
        // closing the last one drops back. NSPanel is excluded so the overlay
        // pill never summons a Dock icon; minimized windows still count as
        // open, since that's where they live.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowVisibilityChanged(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowVisibilityChanged(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
        updateActivationPolicy()

        if !PlumaApp.isRunningTests {
            startPermissionSetup()
        }
    }

    /// Keeps permission state fresh, resumes a guide a restart interrupted, and
    /// on a first launch that is missing access opens the window where the
    /// setup card is waiting — it never opens System Settings unasked.
    private func startPermissionSetup() {
        let center = PermissionCenter.shared
        center.start()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in PermissionCenter.shared.refresh() }
        }
        Task { @MainActor [weak self] in
            // Let the scenes and the Caps Lock expander finish starting first.
            try? await Task.sleep(for: .milliseconds(1500))
            center.refresh()
            if Preferences.permissionGuideInProgress() {
                PermissionGuideController.shared.resumeIfNeeded()
            } else if center.hasMissingRequired, !Preferences.permissionGuideOffered() {
                Preferences.setPermissionGuideOffered(true)
                MainNavigation.shared.navigate(to: .overview)
                self?.showMainWindow()
            }
        }
    }

    @objc private func windowVisibilityChanged(_ notification: Notification) {
        // During willClose the window still reports isVisible, so let the
        // close settle before counting.
        DispatchQueue.main.async { [weak self] in
            self?.updateActivationPolicy()
        }
    }

    private func updateActivationPolicy() {
        // Only normal-level app windows count: the menu bar status item's
        // NSStatusBarWindow is always visible at .statusBar level, and the
        // overlay pill is an NSPanel — both would pin us to .regular forever.
        let hasOpenWindow = NSApp.windows.contains { window in
            !(window is NSPanel) && window.level == .normal
                && (window.isVisible || window.isMiniaturized)
        }
        NSApp.setActivationPolicy(hasOpenWindow ? .regular : .accessory)
    }

    // Launching the app again (Finder, Spotlight, `open`) while it is already
    // running sends a reopen event, not a new process. As a menu-bar accessory
    // with the window closed there was no handler, so the launch did nothing
    // and the app looked dead. Bring the main window back instead.
    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        showMainWindow()
        return false
    }

    /// Raises the main window if SwiftUI still holds it (a closed `Window`
    /// scene keeps its NSWindow), otherwise asks the always-alive menu bar
    /// label to open it via `openWindow`.
    func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let main = NSApp.windows.first { window in
            !(window is NSPanel) && window.level == .normal && window.canBecomeMain
        }
        if let main {
            if main.isMiniaturized { main.deminiaturize(nil) }
            main.makeKeyAndOrderFront(nil)
        } else {
            NotificationCenter.default.post(name: .plumaOpenMainWindow, object: nil)
        }
    }

    // Autocomplete keeps working from the menu bar after the window closes.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        CapsLockExpander.shared.stopMonitoring()
    }
}

extension Notification.Name {
    /// Posted when AppKit asks for the main window but no NSWindow exists yet.
    static let plumaOpenMainWindow = Notification.Name("pluma.openMainWindow")
}
