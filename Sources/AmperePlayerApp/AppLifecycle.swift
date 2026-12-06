#if os(macOS)
import AmpereAudio
import AppKit

/// Application delegate for the window lifecycle: closing the window does not
/// quit the app (the Dock icon reopens it), and "Keep running when closed"
/// hides the window instead of closing it.
@MainActor
final class AmpereAppDelegate: NSObject, NSApplicationDelegate {
    /// SwiftUI installs its own `AppDelegate` as `NSApplication.shared.delegate`
    /// and forwards to this instance, so we have to register ourselves.
    private(set) static weak var current: AmpereAppDelegate?

    static var shared: AmpereAppDelegate? { current }

    override init() {
        super.init()
        AmpereAppDelegate.current = self
    }

    /// Installed by the shell so the delegate can ask SwiftUI to open a new
    /// window when the Dock icon is clicked after the window was closed.
    var reopenHandler: (() -> Void)?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // macOS otherwise injects "Show Tab Bar" and "Show All Tabs" at the top
        // of the View menu. Ampere is a single-window app, so automatic tabbing
        // stays off.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the last window leaves the app running.
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { reopenHandler?() }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let playable = urls.filter { Track.isSupported(url: $0) }
        guard !playable.isEmpty else { return }
        NotificationCenter.default.post(name: .openFilesFromSystem, object: playable)
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        let urls = filenames.map { URL(fileURLWithPath: $0) }.filter { Track.isSupported(url: $0) }
        guard !urls.isEmpty else { return }
        NotificationCenter.default.post(name: .openFilesFromSystem, object: urls)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Preferences.shared.saveNow()
    }
}

/// The Dock icon is hidden only while "Hide from Dock" is on *and* the window
/// is itself hidden.
@MainActor
enum AppActivation {
    static func applyDockVisibility() {
        let windowHidden = !(NSApplication.shared.windows.first { $0.canBecomeMain }?.isVisible ?? false)
        let hide = Preferences.shared.hideFromDock && windowHidden
        NSApplication.shared.setActivationPolicy(hide ? .accessory : .regular)
    }
}

/// Closing hides instead of quitting when "Close to tray" is on, and the
/// window cannot be resized by the user. Every other delegate message is forwarded to
/// SwiftUI's own delegate so its window management keeps working.
@MainActor
final class WindowCloseGuard: NSObject, NSWindowDelegate {
    static let shared = WindowCloseGuard()

    /// Only ever touched from AppKit's main-thread delegate callbacks.
    nonisolated(unsafe) private var original: NSWindowDelegate?

    func install(on window: NSWindow) {
        guard window.delegate !== self else { return }
        original = window.delegate
        window.delegate = self
    }

    /// True when closing the window should keep the app running with the window
    /// hidden.
    private var hidesInsteadOfClosing: Bool {
        Preferences.shared.closeToTray || Preferences.shared.hideFromDock
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard hidesInsteadOfClosing else { return true }
        sender.orderOut(nil)
        AppActivation.applyDockVisibility()
        return false
    }

    /// `NSWindow` calls this only while the *user* drags an edge (or the zoom
    /// button); `setFrame` — compact mode, window restore, and the fullscreen
    /// transition — never comes through here. Returning the current size is
    /// therefore a fixed window: the drag is refused but
    /// the app can still size itself. Pinning `contentMinSize`/`contentMaxSize`
    /// is not enough on its own, because SwiftUI resets them from the root
    /// view's layout whenever it updates.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        if WindowCloseGuard.allowResize {
            return frameSize
        }
        return sender.frame.size
    }

    /// Stands the fixed-size guard down while the app itself resizes the window
    /// (the native fullscreen transition).
    nonisolated(unsafe) static var allowResize = false

    /// Frame and content size captured before the visualizer enters fullscreen.
    /// `windowWillExitFullScreen` applies these so AppKit animates back to the
    /// side window instead of the unconstrained fullscreen size.
    nonisolated(unsafe) static var restoreFrame: NSRect?
    nonisolated(unsafe) static var restoreContentSize: NSSize?

    /// While true, SwiftUI's hosting view must not push a new window frame.
    /// Set for the whole visualizer fullscreen session, including the zoom in.
    nonisolated(unsafe) static var suspendHostingSizing = false

    // MARK: - Transparent forwarding

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return original?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let original, original.responds(to: aSelector) { return original }
        return super.forwardingTarget(for: aSelector)
    }
}
#endif
