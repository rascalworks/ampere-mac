import AmpereAudio
#if os(macOS)
import AppKit
#endif
import Metal
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Theme Palette (Direct port of src/styles.css :root)

enum AmperePalette {
    static let bgDeep = Color(red: 0.024, green: 0.024, blue: 0.055)       // #06060e
    static let bgPanel = Color(red: 0.055, green: 0.055, blue: 0.110)      // #0e0e1c
    static let stroke = Color(red: 0.471, green: 0.549, blue: 1.0).opacity(0.20)
    static let strokeStrong = Color(red: 0.0, green: 0.941, blue: 1.0).opacity(0.50)
    static let neonCyan = Color(red: 0.0, green: 0.941, blue: 1.0)         // #00f0ff
    static let neonMagenta = Color(red: 1.0, green: 0.169, blue: 0.839)    // #ff2bd6
    static let neonViolet = Color(red: 0.545, green: 0.361, blue: 1.0)     // #8b5cff
    static let neonLime = Color(red: 0.722, green: 1.0, blue: 0.290)       // #b8ff4a
    static let textPrimary = Color(red: 0.933, green: 0.945, blue: 1.0)    // #eef1ff
    static let textDim = Color(red: 0.545, green: 0.573, blue: 0.722)      // #8b92b8
    static let danger = Color(red: 1.0, green: 0.302, blue: 0.427)         // #ff4d6d

    static let eqColors: [Color] = [
        Color(red: 0.608, green: 0.906, blue: 1.000), // PRE  #9be7ff
        Color(red: 0.714, green: 1.000, blue: 0.361), // 60   #b6ff5c
        Color(red: 0.553, green: 1.000, blue: 0.416), // 170  #8dff6a
        Color(red: 0.369, green: 0.941, blue: 0.761), // 310  #5ef0c2
        Color(red: 0.243, green: 0.878, blue: 1.000), // 600  #3ee0ff
        Color(red: 0.302, green: 0.718, blue: 1.000), // 1K   #4db7ff
        Color(red: 0.478, green: 0.635, blue: 1.000), // 3K   #7aa2ff
        Color(red: 1.000, green: 0.882, blue: 0.290), // 6K   #ffe14a
        Color(red: 1.000, green: 0.757, blue: 0.290), // 12K  #ffc14a
        Color(red: 1.000, green: 0.690, blue: 0.125)  // 16K  #ffb020
    ]
}

@main
struct AmperePlayerApp: App {
#if os(macOS)
    @NSApplicationDelegateAdaptor(AmpereAppDelegate.self) private var appDelegate
#endif
    @State private var player: LocalPlayer
    @State private var radio: RadioController
#if os(macOS)
    @State private var menuBar: MenuBarController?
    @State private var widgetFace: WidgetFacePublisher?
#endif

    init() {
        let localPlayer = LocalPlayer()
        let radioController = RadioController(graph: localPlayer.graph, localPlayer: localPlayer)
        _player = State(initialValue: localPlayer)
        _radio = State(initialValue: radioController)

        // Never launch into compact mode.
        if Preferences.shared.compactMode {
            Preferences.shared.compactMode = false
        }

        #if os(macOS)
        // The Dock icon is always showing at launch. It only disappears once the
        // window is hidden while "Hide from Dock" is on.
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        _menuBar = State(initialValue: MenuBarController(
            player: localPlayer,
            radio: radioController,
            prefs: .shared
        ))
        _widgetFace = State(initialValue: WidgetFacePublisher(
            player: localPlayer,
            radio: radioController
        ))
        #endif
    }

    var body: some Scene {
        WindowGroup("Ampere", id: "main") {
            AmpereShellView(player: player, radio: radio, prefs: .shared)
                // Lower bounds exist so compact mode can shrink to a 680x44 bar.
                // The real width follows which panes are open; see `contentSize`.
                .frame(
                    minWidth: 560,
                    maxWidth: .infinity,
                    // 16 + the 28pt title-bar safe area AppKit keeps in the
                    // window's minimum, so compact mode can reach 680x44.
                    minHeight: 16,
                    idealHeight: 740,
                    maxHeight: .infinity
                )
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open Audio Files…") {
                    NotificationCenter.default.post(name: .openAudioFilesRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Scan Music Folder…") {
                    NotificationCenter.default.post(name: .openAudioFolderRequested, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Divider()

                Button("Save Playlist…") {
                    NotificationCenter.default.post(name: .savePlaylistRequested, object: nil)
                }
                .keyboardShortcut("s", modifiers: [.command])

                Button("Load Playlist…") {
                    NotificationCenter.default.post(name: .loadPlaylistRequested, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command])
            }
            CommandMenu("Playback") {
                Button(radio.isPlaying ? "Stop Radio" : (player.state == .playing ? "Pause" : "Play")) {
                    if radio.isPlaying {
                        radio.stop()
                    } else {
                        player.togglePlayPause()
                    }
                }
                .keyboardShortcut("p", modifiers: [.command])

                Button("Stop") {
                    radio.stop()
                    player.stop()
                }

                Divider()

                Button("Next Track / Station") {
                    if radio.isPlaying {
                        radio.playNextStation()
                    } else {
                        player.nextTrack()
                    }
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])

                Button("Previous Track / Station") {
                    if radio.isPlaying {
                        radio.playPreviousStation()
                    } else {
                        player.previousTrack()
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])

                Divider()

                Button("I'm Feeling Lucky") {
                    Task { await radio.feelingLucky() }
                }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .toolbar) {
                // Panel toggles write the same preferences the views read.
                Button("Toggle Radio Panel") { Preferences.shared.radioPanelOpen.toggle() }
                    .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("Toggle Library Panel") { Preferences.shared.libraryPanelOpen.toggle() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])

                Toggle("Equalizer", isOn: prefBinding(\.equalizerOpen))
                    .keyboardShortcut("e", modifiers: [.command, .shift])

                Toggle("Playlist", isOn: prefBinding(\.playlistOpen))
                    .keyboardShortcut("p", modifiers: [.command, .shift])

                Toggle("Visualizer", isOn: prefBinding(\.visualizerOpen))
                    .keyboardShortcut("v", modifiers: [.command, .shift])

                Button("Choose Visualizer…") {
                    NotificationCenter.default.post(name: .openVisualizersRequested, object: nil)
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()

                Toggle("Always on Top", isOn: prefBinding(\.alwaysOnTop))
                    .keyboardShortcut("t", modifiers: [.command, .shift])

                Toggle("Compact Mode", isOn: prefBinding(\.compactMode))
                    .keyboardShortcut("m", modifiers: [.command, .shift])

                Toggle("Hide from Dock", isOn: prefBinding(\.hideFromDock))
            }
            // Reference links, plus the open-source attributions for what the
            // app bundles. There is no in-app updater.
            CommandGroup(replacing: .help) {
                Button("Radio Browser") { openReferenceSite("https://www.radio-browser.info/") }
                Button("SomaFM") { openReferenceSite("https://somafm.com/") }
                Button("Radio Paradise") { openReferenceSite("https://radioparadise.com/") }
                Button("GitHub Releases") { openReferenceSite("https://github.com/app-dist/ampere-releases/releases") }

                Divider()

                Button("Licenses") {
                    NotificationCenter.default.post(name: .openLicensesRequested, object: nil)
                }
            }
        }
    }
}

/// Menu checkbox bound straight to the shared preferences store, so a menu item
/// and the matching in-window toggle can never disagree.
private func prefBinding(_ keyPath: ReferenceWritableKeyPath<Preferences, Bool>) -> Binding<Bool> {
    // `Binding` closures are `@Sendable`. A key path is not, and `Preferences.shared`
    // is main-actor isolated, so the path is handed across explicitly and the
    // closures stay on the main actor.
    nonisolated(unsafe) let path = keyPath
    return Binding(
        get: { @MainActor in Preferences.shared[keyPath: path] },
        set: { @MainActor in Preferences.shared[keyPath: path] = $0 }
    )
}

/// Opens one of the Help menu's reference sites in the default browser.
private func openReferenceSite(_ address: String) {
    guard let url = URL(string: address) else { return }
    NSWorkspace.shared.open(url)
}

extension Notification.Name {
    static let openAudioFilesRequested = Notification.Name("AmpereOpenAudioFilesRequested")
    static let openAudioFolderRequested = Notification.Name("AmpereOpenAudioFolderRequested")
    static let savePlaylistRequested = Notification.Name("AmpereSavePlaylistRequested")
    static let loadPlaylistRequested = Notification.Name("AmpereLoadPlaylistRequested")
    static let openVisualizersRequested = Notification.Name("AmpereOpenVisualizersRequested")
    static let openLicensesRequested = Notification.Name("AmpereOpenLicensesRequested")
    static let openFilesFromSystem = Notification.Name("AmpereOpenFilesFromSystem")
}

#if os(macOS)
/// `NSHostingView` is generic, so the sizing switch is reached through a
/// protocol the class already implements.
@MainActor
private protocol HostingSizingAccess: AnyObject {
    var sizingOptions: NSHostingSizingOptions { get set }
}

@MainActor
extension NSHostingView: HostingSizingAccess {}

/// Makes the window use a full-size content view so the app's own title bar sits
/// on the same row as the macOS traffic lights.
///
/// It also fixes the window size so the radio, player, and library panes all
/// fit. The user cannot resize it.
struct WindowChromeConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView() }
    func updateNSView(_ nsView: NSView, context: Context) {
        // Re-applied on every SwiftUI pass. A spectrum tick during the zoom
        // would otherwise turn hosting-view sizing back on and stretch the window.
        guard WindowCloseGuard.suspendHostingSizing, let window = nsView.window else { return }
        Self.setHostingSizingSuspended(true, on: window)
    }

    static let stageWidth: CGFloat = 440
    static let radioWidth: CGFloat = 316
    static let libraryWidth: CGFloat = 300
    static let contentHeight: CGFloat = 740

    /// Width for the panes that are actually open. The library (playlist) column
    /// is 300pt, so the window grows only while that pane is showing.
    static func contentSize(radioOpen: Bool, libraryOpen: Bool) -> NSSize {
        var width = stageWidth + 28
        if radioOpen { width += radioWidth + 12 }
        if libraryOpen { width += libraryWidth + 12 }
        return NSSize(width: width, height: contentHeight)
    }

    static var standardSize: NSSize { contentSize(radioOpen: true, libraryOpen: false) }

    /// While the visualizer fullscreen transition is running, SwiftUI must not
    /// be allowed to write a new window size. `NSHostingView` otherwise reads
    /// the relaxed maximum and immediately stretches the window to the display,
    /// and the fullscreen zoom then starts from that already-full window.
    @MainActor
    static func setHostingSizingSuspended(_ suspended: Bool, on window: NSWindow) {
        func walk(_ view: NSView) {
            if let hosting = view as? HostingSizingAccess {
                hosting.sizingOptions = suspended ? [] : .standardBounds
            }
            view.subviews.forEach(walk)
        }
        if let content = window.contentView {
            walk(content)
        }
    }

    @MainActor
    static func configure(_ window: NSWindow, size: NSSize = standardSize) {
        window.styleMask.insert(.fullSizeContentView)
        // Pinning the content size keeps the window fixed (dragging an edge cannot
        // change it, and the zoom button is disabled), while leaving `.resizable`
        // in the mask — AppKit refuses to run the native fullscreen transition
        // for a window that cannot resize, which is what the visualizer needs.
        window.styleMask.insert(.resizable)
        window.contentMinSize = size
        window.contentMaxSize = size
        // Frame-level bounds as well: AppKit's live-resize uses `minSize` /
        // `maxSize`, and SwiftUI rewrites the content bounds from the root
        // view's layout during the first render.
        let frameBounds = window.frameRect(forContentRect: NSRect(origin: .zero, size: size)).size
        window.minSize = frameBounds
        window.maxSize = frameBounds
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        WindowCloseGuard.shared.install(on: window)
        // Ampere manages its own fixed window size explicitly. Keeping NSHostingView
        // sizingOptions empty prevents AppKit from re-running full-window SwiftUI
        // layout passes (systemLayoutSizeFittingSize) on every animated frame.
        setHostingSizingSuspended(true, on: window)
        centerTrafficLights(in: window)
    }

    /// Height of the app's own title bar (`#titlebar`), which shares its row with
    /// the traffic lights.
    static let titleBarHeight: CGFloat = 44

    /// AppKit keeps the
    /// buttons in a 28pt strip flush with the top of the window; nudge that strip
    /// so they end up centred in the app's taller title bar instead.
    @MainActor
    private static func centerTrafficLights(in window: NSWindow) {
        guard let container = window.standardWindowButton(.closeButton)?.superview else { return }
        let systemTitleBarHeight: CGFloat = 28
        var frame = container.frame
        frame.origin.y = -(titleBarHeight - systemTitleBarHeight) / 2
        container.frame = frame
    }

    final class ChromeView: NSView {
        /// The window this view has already sized, so closing the window and
        /// reopening it from the Dock sizes the new window too.
        private weak var sizedWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            WindowChromeConfigurator.configure(window)
            guard sizedWindow !== window else { return }
            sizedWindow = window
            // `viewDidMoveToWindow` can run before SwiftUI has laid the content
            // out, so size on the next turn of the run loop. AppKit also re-lays
            // out the title bar (and resets the traffic lights) whenever the
            // window changes size, so re-apply the chrome afterwards.
            Task { @MainActor [weak self] in
                guard let window = self?.window else { return }
                try? await Task.sleep(for: .milliseconds(400))
                let size = window.contentRect(forFrameRect: window.frame).size
                WindowChromeConfigurator.configure(window, size: size)
            }
        }

        // Purely a configuration hook — never intercept clicks.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

/// Lets the custom title bar drag the window. The window is not resizable, so
/// a double click does nothing.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
#endif

// MARK: - Root Shell (#shell, #titlebar, #workspace, #footer)

struct AmpereShellView: View {
    @Bindable var player: LocalPlayer
    @Bindable var radio: RadioController
    @Bindable var prefs: Preferences

    @State private var visualizerMode: StageDeckView.VisualizerMode = .milkdrop
    @State private var milkdropPresetIndex = 0
    @State private var presetNames: [String] = StageDeckView.defaultPresetNames
    @State private var customPresets: [CustomVisualizerPreset] = CustomVisualizerStore.loadAll()
    @State private var vizFullscreen = false
    /// Set for the duration of the enter animation. Size limits stay pinned
    /// until `willEnterFullScreen`, then the zoom is allowed to grow.
    @State private var vizFullscreenPending = false
    @State private var showingLicenses = false
    @Environment(\.openWindow) private var openWindow
    #if os(macOS)
    @State private var preCompactFrame: NSRect?
    @State private var preFullscreenFrame: NSRect?
    #endif

    var body: some View {
        ZStack {
            // Deep space radial + linear background (#shell)
            LinearGradient(
                colors: [
                    Color(red: 0.039, green: 0.039, blue: 0.094),
                    AmperePalette.bgDeep,
                    Color(red: 0.055, green: 0.031, blue: 0.102)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            // Subtle ambient radial glows
            GeometryReader { geo in
                ZStack {
                    RadialGradient(
                        colors: [AmperePalette.neonCyan.opacity(0.14), .clear],
                        center: .topLeading,
                        startRadius: 10,
                        endRadius: geo.size.width * 0.65
                    )
                    RadialGradient(
                        colors: [AmperePalette.neonMagenta.opacity(0.11), .clear],
                        center: .topTrailing,
                        startRadius: 10,
                        endRadius: geo.size.width * 0.55
                    )
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                titleBar
                if !prefs.compactMode {
                    HStack(alignment: .top, spacing: 12) {
                        if prefs.radioPanelOpen {
                            RadioSidebarView(radio: radio, player: player)
                                .frame(width: 316)
                                .frame(maxHeight: .infinity)
                                .transition(.move(edge: .leading).combined(with: .opacity))
                        }

                        StageDeckView(
                            player: player,
                            radio: radio,
                            libraryPanelOpen: $prefs.libraryPanelOpen,
                            equalizerOpen: $prefs.equalizerOpen,
                            visualizerOpen: $prefs.visualizerOpen,
                            visualizerMode: $visualizerMode,
                            milkdropPresetIndex: $milkdropPresetIndex,
                            presetNames: $presetNames,
                            customPresets: $customPresets,
                            storedPresetName: $prefs.visualizerPreset,
                            onToggleFullscreen: { setVizFullscreen(!vizFullscreen) },
                            concealed: vizFullscreen
                        )
                        .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)

                        if prefs.libraryPanelOpen {
                            LibrarySidebarView(player: player, radio: radio)
                                .frame(width: 300)
                                .frame(maxHeight: .infinity)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 8)

                    footerBar
                }
            }
            // The window uses a full-size content view, so the app's own title
            // bar has to be allowed under the traffic-light strip; otherwise
            // SwiftUI insets it by the title-bar height and the two stop sharing
            // a row.
            .ignoresSafeArea(.container, edges: .top)

        }
        .overlay {
            if vizFullscreen {
                VisualizerFullscreenOverlay(
                    player: player,
                    radio: radio,
                    mode: visualizerMode,
                    presetIndex: $milkdropPresetIndex,
                    presetNames: $presetNames,
                    customPresets: customPresets,
                    onExit: { setVizFullscreen(false) }
                )
                .transition(.opacity)
            } else if vizFullscreenPending {
                Color.black.ignoresSafeArea()
            }
        }
        #if os(macOS)
        .background(WindowChromeConfigurator().frame(width: 1, height: 1))
        #endif
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
            guard vizFullscreenPending, let window = note.object as? NSWindow else { return }
            // The hosting view is already barred from resizing the window.
            // Raising the limit here only lets AppKit's own zoom grow it.
            WindowChromeConfigurator.setHostingSizingSuspended(true, on: window)
            WindowCloseGuard.allowResize = true
            let unlimited = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            window.contentMinSize = NSSize(width: 1, height: 1)
            window.contentMaxSize = unlimited
            window.minSize = NSSize(width: 1, height: 1)
            window.maxSize = unlimited
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard vizFullscreenPending else { return }
            vizFullscreenPending = false
            vizFullscreen = true
            // The window was hidden for the zoom. Put it back on the next turn,
            // once the visualizer overlay is in the hierarchy.
            let window = note.object as? NSWindow
            DispatchQueue.main.async {
                window?.contentView?.alphaValue = 1
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
            guard let window = note.object as? NSWindow else { return }
            prepareFullscreenExit(for: window)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            if vizFullscreen { vizFullscreen = false }
            // Native fullscreen can be exited straight from AppKit (Escape or
            // the menu). The target frame was set in will-exit; pin the chrome
            // once the transition has finished.
            if let window = note.object as? NSWindow {
                finishFullscreenExit(for: window)
            }
        }
        .onAppear {
            visualizerMode = prefs.visualizerMode == "grid" ? .gridScope : .milkdrop
            applyPanelWindowSize()
            applyAlwaysOnTop()
            #if os(macOS)
            // Let the Dock icon (and the tray) reopen the window after it closed.
            AmpereAppDelegate.shared?.reopenHandler = { [openWindow] in
                openWindow(id: "main")
            }
            #endif
        }
        .onChange(of: prefs.compactMode) { _, compact in
            applyCompactWindow(compact)
        }
        .onChange(of: prefs.radioPanelOpen) { _, _ in
            applyPanelWindowSize()
        }
        .onChange(of: prefs.libraryPanelOpen) { _, _ in
            applyPanelWindowSize()
        }
        .onChange(of: prefs.visualizerOpen) { _, open in
            if !open, vizFullscreen { setVizFullscreen(false) }
        }
        .onChange(of: visualizerMode) { _, mode in
            prefs.visualizerMode = (mode == .gridScope) ? "grid" : "milkdrop"
        }
        .onChange(of: milkdropPresetIndex) { _, index in
            guard index >= 0, index < presetNames.count else { return }
            prefs.visualizerPreset = presetNames[index]
        }
        .onChange(of: prefs.alwaysOnTop) { _, _ in
            applyAlwaysOnTop()
        }
        .onChange(of: prefs.hideFromDock) { _, hidden in
            // Hiding the window is what takes the Dock icon away.
            #if os(macOS)
            if hidden { mainWindow?.orderOut(nil) }
            AppActivation.applyDockVisibility()
            #endif
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            prefs.saveNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openLicensesRequested)) { _ in
            showingLicenses = true
        }
        .sheet(isPresented: $showingLicenses) {
            LicensesView()
        }
    }

    /// Grows or shrinks the fixed window to the panes that are open.
    private func applyPanelWindowSize() {
        #if os(macOS)
        guard !prefs.compactMode, !vizFullscreen, let window = mainWindow else { return }
        let size = WindowChromeConfigurator.contentSize(
            radioOpen: prefs.radioPanelOpen,
            libraryOpen: prefs.libraryPanelOpen
        )
        WindowChromeConfigurator.configure(window, size: size)
        window.setContentSize(size)
        #endif
    }

    private func applyAlwaysOnTop() {
        #if os(macOS)
        guard let window = mainWindow else { return }
        window.level = prefs.alwaysOnTop ? .floating : .normal
        #endif
    }

    /// Compact mode is a 680x44 window (a bare title bar); the normal window
    /// fits the radio, player, and library panes. Both resize programmatically,
    /// since the window itself is not user-resizable.
    private func applyCompactWindow(_ compact: Bool) {
        #if os(macOS)
        guard let window = mainWindow else { return }
        if compact {
            if preCompactFrame == nil { preCompactFrame = window.frame }
            // Compact mode hides the traffic lights.
            window.standardWindowButton(.closeButton)?.superview?.isHidden = true
            // The compact bar is a fixed 680x44 as well, so drop `.resizable`
            // for the duration (it comes back below — the visualizer's native
            // fullscreen transition needs it) and relax the pinned content size,
            // otherwise the minimum plus the title-bar safe area would keep the
            // window taller than the bar.
            window.styleMask.remove(.resizable)
            window.contentMinSize = NSSize(width: 1, height: 1)
            window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            var frame = window.frame
            frame.origin.y += frame.height - 44
            frame.size = NSSize(width: 680, height: 44)
            window.setFrame(frame, display: true, animate: true)
        } else {
            window.standardWindowButton(.closeButton)?.superview?.isHidden = false
            if let saved = preCompactFrame {
                window.setFrame(saved, display: true, animate: true)
            } else {
                window.setContentSize(WindowChromeConfigurator.standardSize)
                window.center()
            }
            preCompactFrame = nil
            WindowChromeConfigurator.configure(window)
        }
        #endif
    }

    #if os(macOS)
    private var mainWindow: NSWindow? {
        NSApplication.shared.windows.first(where: { $0.canBecomeMain })
    }
    #endif

    /// The version `scripts/build-app.sh` stamped into the bundle from
    /// `App/Info.plist`. A plain `swift run` has no bundle, so it falls back to `dev`.
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    private func setVizFullscreen(_ on: Bool) {
        #if os(macOS)
        guard let window = mainWindow else {
            withAnimation(.easeInOut(duration: 0.2)) { vizFullscreen = on }
            return
        }
        if on {
            if preFullscreenFrame == nil { preFullscreenFrame = window.frame }
            WindowCloseGuard.restoreFrame = preFullscreenFrame
            WindowCloseGuard.restoreContentSize = WindowChromeConfigurator.contentSize(
                radioOpen: prefs.radioPanelOpen,
                libraryOpen: prefs.libraryPanelOpen
            )
            if window.styleMask.contains(.fullScreen) {
                withAnimation(.easeInOut(duration: 0.2)) { vizFullscreen = true }
            } else {
                // Keep the normal layout until the zoom has finished. Turning
                // the visualizer on first, or relaxing the size limit while
                // SwiftUI can still size the window, stretches it to the
                // display and the fullscreen transition then just cuts.
                vizFullscreenPending = true
                WindowCloseGuard.suspendHostingSizing = true
                WindowChromeConfigurator.setHostingSizingSuspended(true, on: window)
                WindowCloseGuard.allowResize = false
                // Hide the deck immediately. The zoom otherwise shows the app
                // stretched to the display before the visualizer is up.
                window.backgroundColor = .black
                window.contentView?.alphaValue = 0
                window.toggleFullScreen(nil)
            }
        } else {
            vizFullscreenPending = false
            window.contentView?.alphaValue = 1
            withAnimation(.easeInOut(duration: 0.2)) { vizFullscreen = false }
            if window.styleMask.contains(.fullScreen) {
                WindowCloseGuard.allowResize = true
                window.toggleFullScreen(nil)
            } else {
                finishFullscreenExit(for: window)
            }
        }
        #else
        withAnimation(.easeInOut(duration: 0.2)) { vizFullscreen = on }
        #endif
    }

    #if os(macOS)
    /// AppKit restores whatever content size is current when fullscreen ends.
    /// SwiftUI has by then stretched that size to the display, so the exit
    /// lands on a screen-sized window and a later `setFrame` snaps it down.
    /// Pin the saved side-window frame here, while AppKit is still choosing
    /// the animation target.
    private func prepareFullscreenExit(for window: NSWindow) {
        WindowCloseGuard.allowResize = true
        let contentSize = WindowCloseGuard.restoreContentSize ?? WindowChromeConfigurator.contentSize(
            radioOpen: prefs.radioPanelOpen,
            libraryOpen: prefs.libraryPanelOpen
        )
        window.contentMinSize = contentSize
        window.contentMaxSize = contentSize
        let frameBounds = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize)).size
        window.minSize = frameBounds
        window.maxSize = frameBounds
        if let frame = WindowCloseGuard.restoreFrame ?? preFullscreenFrame {
            window.setFrame(frame, display: false, animate: false)
        }
    }

    /// Re-pins the fixed window once the fullscreen transition has finished.
    private func finishFullscreenExit(for window: NSWindow) {
        let target = WindowCloseGuard.restoreFrame ?? preFullscreenFrame
        WindowCloseGuard.restoreFrame = nil
        WindowCloseGuard.restoreContentSize = nil
        preFullscreenFrame = nil
        if let target, !window.styleMask.contains(.fullScreen) {
            window.setFrame(target, display: true, animate: false)
        }
        let size = WindowChromeConfigurator.contentSize(
            radioOpen: prefs.radioPanelOpen,
            libraryOpen: prefs.libraryPanelOpen
        )
        window.contentView?.alphaValue = 1
        WindowChromeConfigurator.configure(window, size: size)
        WindowCloseGuard.suspendHostingSizing = false
        WindowCloseGuard.allowResize = false
    }
    #endif

    // MARK: - Title Bar (#titlebar)

    private var titleBar: some View {
        let isLive = radio.isPlaying || player.state == .playing
        let hasTrack = isLive || player.currentTrack != nil
        let nowPlayingText: String = {
            if radio.isPlaying, let station = radio.selectedStation {
                if let title = radio.streamTitle, !title.isEmpty {
                    return "\(station.name) — \(title)"
                }
                return station.name
            }
            if let track = player.currentTrack {
                return "\(track.title) — \(track.artist)"
            }
            return "Ready"
        }()

        return HStack(spacing: 12) {
            if prefs.compactMode {
                // Single-row compact radio player (#compact-bar)
                HStack(spacing: 8) {
                    LCDSpectrumBarsView(graph: player.graph)
                    .frame(width: 112, height: 26)
                    .background(Color(red: 0.0, green: 0.047, blue: 0.078).opacity(0.55))
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                    Text(radio.selectedStation?.name ?? player.currentTrack?.title ?? "Pick a station")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AmperePalette.textPrimary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    HStack(spacing: 6) {
                        MetalTransportButton(systemImage: "backward.end.fill", width: 28, isMain: false, isPlaying: false) {
                            if radio.isPlaying { radio.playPreviousStation() } else { player.previousTrack() }
                        }
                        MetalTransportButton(
                            systemImage: isLive ? "pause.fill" : "play.fill",
                            width: 28,
                            isMain: true,
                            isPlaying: isLive
                        ) {
                            if radio.isPlaying {
                                radio.stop()
                            } else if radio.selectedStation != nil {
                                radio.playSelectedStation()
                            } else {
                                player.togglePlayPause()
                            }
                        }
                        MetalTransportButton(systemImage: "stop.fill", width: 28, isMain: false, isPlaying: false) {
                            radio.stop()
                            player.stop()
                        }
                        MetalTransportButton(systemImage: "forward.end.fill", width: 28, isMain: false, isPlaying: false) {
                            if radio.isPlaying { radio.playNextStation() } else { player.nextTrack() }
                        }
                    }

                    WinControlButton(
                        systemImage: "rectangle.compress.vertical",
                        isActive: true,
                        activeColor: AmperePalette.neonLime,
                        help: "Exit compact mode"
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            prefs.compactMode = false
                        }
                    }
                }
                .padding(.leading, 74)
                .padding(.trailing, 10)
            } else {
                // Leave room for macOS window traffic lights on the left
                HStack(spacing: 9) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.08, green: 0.12, blue: 0.24),
                                        Color(red: 0.04, green: 0.05, blue: 0.12)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 22, height: 22)
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(
                                        LinearGradient(
                                            colors: [AmperePalette.neonCyan, AmperePalette.neonMagenta],
                                            startPoint: .topLeading,
                                            endPoint: .bottomTrailing
                                        ),
                                        lineWidth: 1.2
                                    )
                            )
                            .shadow(color: AmperePalette.neonCyan.opacity(0.55), radius: 7)
                            .shadow(color: AmperePalette.neonMagenta.opacity(0.35), radius: 11)

                        Text("A")
                            .font(.system(size: 12, weight: .heavy, design: .rounded))
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [.white, AmperePalette.neonCyan, AmperePalette.neonMagenta],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                    }

                    Text("AMPERE")
                        .font(.system(size: 12, weight: .bold))
                        .tracking(2.4)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.white, AmperePalette.neonCyan, AmperePalette.neonMagenta],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                .padding(.leading, 78)

                Spacer()

                // Center Now-Playing Pill (#now-playing)
                HStack(spacing: 8) {
                    if isLive {
                        TitleBarLiveBarsView(graph: player.graph)
                            .frame(width: 14, height: 12)
                    }
                    Text(nowPlayingText)
                        .font(.system(size: 11, weight: .medium))
                        .tracking(0.4)
                        .foregroundStyle(hasTrack ? AmperePalette.textPrimary : AmperePalette.textDim)
                        .lineLimit(1)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(
                            isLive
                                ? AnyShapeStyle(
                                    LinearGradient(
                                        colors: [
                                            AmperePalette.neonCyan.opacity(0.10),
                                            AmperePalette.neonMagenta.opacity(0.08)
                                        ],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                : AnyShapeStyle(Color.black.opacity(0.22))
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isLive
                                ? AmperePalette.neonCyan.opacity(0.40)
                                : (hasTrack ? AmperePalette.neonCyan.opacity(0.28) : Color.clear),
                            lineWidth: 1
                        )
                )
                .shadow(color: isLive ? AmperePalette.neonCyan.opacity(0.14) : .clear, radius: 9)

                Spacer()

                // Right Window Controls (.win-controls)
                HStack(spacing: 5) {
                    WinControlButton(
                        systemImage: "dot.radiowaves.left.and.right",
                        isActive: prefs.radioPanelOpen,
                        activeColor: AmperePalette.neonCyan,
                        help: "Toggle radio (⌘⇧R)"
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            prefs.radioPanelOpen.toggle()
                        }
                    }

                    WinControlButton(
                        systemImage: "square.split.2x1",
                        isActive: prefs.libraryPanelOpen,
                        activeColor: AmperePalette.neonMagenta,
                        help: "Toggle library (⌘⇧B)"
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            prefs.libraryPanelOpen.toggle()
                        }
                    }

                    WinControlButton(
                        systemImage: "arrow.down.to.line",
                        isActive: prefs.alwaysOnTop,
                        activeColor: AmperePalette.neonLime,
                        help: "Always on top"
                    ) {
                        prefs.alwaysOnTop.toggle()
                    }

                    WinControlButton(
                        systemImage: "rectangle.compress.vertical",
                        isActive: prefs.compactMode,
                        activeColor: AmperePalette.neonLime,
                        help: "Compact mode"
                    ) {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            prefs.compactMode.toggle()
                        }
                    }

                    WinControlButton(
                        systemImage: "minus",
                        isActive: false,
                        activeColor: AmperePalette.neonCyan,
                        help: "Minimize"
                    ) {
                        #if os(macOS)
                        NSApplication.shared.mainWindow?.miniaturize(nil)
                        #endif
                    }

                    WinControlButton(
                        systemImage: "xmark",
                        isActive: false,
                        activeColor: AmperePalette.danger,
                        help: "Close"
                    ) {
                        #if os(macOS)
                        // `performClose` (not `close`) so the window-close guard
                        // can keep the app running when "Close to tray" is on.
                        mainWindow?.performClose(nil)
                        #endif
                    }
                }
                .padding(.trailing, 10)
            }
        }
        .frame(height: 44)
        #if os(macOS)
        .background(WindowDragArea())
        #endif
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.11, green: 0.12, blue: 0.23).opacity(0.92),
                    Color(red: 0.047, green: 0.047, blue: 0.094).opacity(0.75)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AmperePalette.stroke)
                .frame(height: 1)
        }
    }

    // MARK: - Footer Bar (#footer)

    private var footerBar: some View {
        let isLive = radio.isPlaying || player.state == .playing
        return HStack {
            HStack(spacing: 6) {
                Circle()
                    .fill(isLive ? AmperePalette.neonLime : AmperePalette.neonCyan)
                    .frame(width: 6, height: 6)
                    .shadow(color: isLive ? AmperePalette.neonLime : AmperePalette.neonCyan, radius: 5)
                Text(isLive ? "Live stream · Butterchurn ready" : "Visualizer · radio · library")
                    .font(.system(size: 11))
                    .tracking(0.4)
                    .foregroundStyle(AmperePalette.textDim)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(Color(red: 0.055, green: 0.055, blue: 0.11).opacity(0.55))
            )
            .overlay(
                Capsule()
                    .strokeBorder(AmperePalette.stroke, lineWidth: 1)
            )

            Spacer()

            Text("Drag tracks · tray tooltip · N next · pin · compact")
                .font(.system(size: 11))
                .tracking(0.4)
                .foregroundStyle(AmperePalette.textDim.opacity(0.85))

            Spacer()

            Text(AmpereShellView.appVersion)
                .font(.system(size: 10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(AmperePalette.neonViolet)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
    }
}

// MARK: - Fullscreen Visualizer Overlay (#grid-visualizer fullscreen)

/// Full-window MilkDrop surface. Double-click or Escape leaves it.
struct VisualizerFullscreenOverlay: View {
    @Bindable var player: LocalPlayer
    @Bindable var radio: RadioController
    let mode: StageDeckView.VisualizerMode
    @Binding var presetIndex: Int
    @Binding var presetNames: [String]
    var customPresets: [CustomVisualizerPreset] = []
    var onExit: () -> Void

    @State private var hintVisible = true

    private var isLive: Bool { radio.isPlaying || player.state == .playing }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            ScopeVisualizerViewport(
                graph: player.graph,
                isPlaying: isLive,
                mode: mode,
                presetIndex: presetIndex,
                customPresets: customPresets,
                onPresetNames: { names in presetNames = names },
                onNextPreset: { advancePreset() },
                onToggleFullscreen: onExit
            )
            .ignoresSafeArea()
            #if os(macOS)
            FullscreenCursorHider()
            #endif
        }
        .overlay(alignment: .top) {
            if hintVisible {
                Text("Double-click or press Esc to exit fullscreen")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.45)))
                    .padding(.top, 18)
                    .transition(.opacity)
            }
        }
        .onExitCommand(perform: onExit)
        .background(
            Button("", action: onExit)
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
        .task {
            try? await Task.sleep(nanoseconds: 2_800_000_000)
            withAnimation(.easeInOut(duration: 0.4)) { hintVisible = false }
        }
    }

    private func advancePreset() {
        let count = max(1, presetNames.count)
        presetIndex = (presetIndex + 1) % count
    }
}

#if os(macOS)
/// Hides the pointer for the whole fullscreen visualizer and puts it back when
/// the overlay goes away. `hide` and `unhide` are balanced so the cursor cannot
/// stay invisible after exit.
struct FullscreenCursorHider: NSViewRepresentable {
    func makeNSView(context: Context) -> CursorHidingView { CursorHidingView() }
    func updateNSView(_ nsView: CursorHidingView, context: Context) {}

    static func dismantleNSView(_ nsView: CursorHidingView, coordinator: ()) {
        nsView.restoreCursor()
    }

    final class CursorHidingView: NSView {
        private var cursorConcealed = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                concealCursor()
            } else {
                restoreCursor()
            }
        }

        fileprivate func concealCursor() {
            guard !cursorConcealed else { return }
            NSCursor.hide()
            cursorConcealed = true
        }

        fileprivate func restoreCursor() {
            guard cursorConcealed else { return }
            NSCursor.unhide()
            cursorConcealed = false
        }
    }
}
#endif

struct WinControlButton: View {
    let systemImage: String
    let isActive: Bool
    let activeColor: Color
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isActive ? activeColor : AmperePalette.textDim)
                .frame(width: 34, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(isActive ? activeColor.opacity(0.12) : Color(red: 0.086, green: 0.094, blue: 0.188).opacity(0.58))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(
                            isActive ? activeColor.opacity(0.45) : AmperePalette.stroke,
                            lineWidth: 1
                        )
                )
                .shadow(color: isActive ? activeColor.opacity(0.2) : .clear, radius: 6)
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

// MARK: - Wrapped Flow Layout (CSS flex-wrap equivalent)

struct GenreFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 280
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: maxWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Left Radio Panel (#radio-panel)

struct RadioSidebarView: View {
    @Bindable var radio: RadioController
    @Bindable var player: LocalPlayer

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            headerSection
            transportCard
            volumeRow
            actionsRow
            quickRow
            if radio.skipOffered {
                tryNextButton
            }
            searchFormRow
            discoverRow
            genreChipsSection
            tabPickerSection
            stationListSection
            Text("Choose a free directory above. Star a station to keep it; star it again to remove it.")
                .font(.system(size: 10))
                .foregroundStyle(AmperePalette.textDim.opacity(0.85))
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.165, green: 0.204, blue: 0.251), // #2a3440
                    Color(red: 0.090, green: 0.114, blue: 0.145), // #171d25
                    Color(red: 0.071, green: 0.094, blue: 0.122)  // #12181f
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(Color(red: 0.365, green: 0.424, blue: 0.486), lineWidth: 1) // #5d6c7c
        )
        .shadow(color: .black.opacity(0.32), radius: 10, y: 4)
        .frame(maxHeight: .infinity, alignment: .top)
        .task {
            if radio.browseStations.isEmpty {
                await radio.loadTopStations()
            }
        }
    }

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("FREE STREAMS")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(2.2)
                    .foregroundStyle(AmperePalette.neonCyan.opacity(0.9))
                Text("Radio Stations")
                    .font(.system(size: 16, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, AmperePalette.neonMagenta],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
            }
            Spacer()
            RadioStatusPillView(radio: radio)
        }
    }

    private var transportCard: some View {
        HStack(spacing: 8) {
            Button {
                radio.togglePlayStop()
            } label: {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    AmperePalette.neonCyan.opacity(0.28),
                                    AmperePalette.neonMagenta.opacity(0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 36, height: 36)
                        .overlay(
                            Circle()
                                .strokeBorder(AmperePalette.neonCyan.opacity(0.45), lineWidth: 1)
                        )
                        .shadow(color: AmperePalette.neonCyan.opacity(0.28), radius: 10)

                    Image(systemName: radio.isPlaying ? "stop.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .disabled(radio.selectedStation == nil)
            .opacity(radio.selectedStation == nil ? 0.45 : 1.0)

            VStack(alignment: .leading, spacing: 2) {
                Text(radio.selectedStation?.name ?? "Pick a station")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(AmperePalette.textPrimary)
                    .lineLimit(1)
                if let streamTitle = radio.streamTitle, !streamTitle.isEmpty {
                    Text(streamTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AmperePalette.neonLime)
                        .lineLimit(1)
                } else {
                    Text(
                        radio.selectedStation.map { "\($0.network) · \($0.genre)" }
                            ?? "Public MP3 / AAC endpoints"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(AmperePalette.textDim)
                    .lineLimit(1)
                }
            }
            Spacer(minLength: 0)

            Button {
                radio.playNextStation()
            } label: {
                Image(systemName: "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(AmperePalette.textDim)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.03))
                    .clipShape(RoundedRectangle(cornerRadius: 9))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(radio.currentStationList.isEmpty)
            .opacity(radio.currentStationList.isEmpty ? 0.4 : 1.0)
            .help("Next station")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.32))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(AmperePalette.neonCyan.opacity(0.16), lineWidth: 1)
        )
    }

    private var volumeRow: some View {
        HStack(spacing: 10) {
            Text("VOL")
                .font(.system(size: 10, weight: .medium))
                .tracking(1.6)
                .foregroundStyle(AmperePalette.textDim)
            NeonHorizontalSlider(
                value: Binding(
                    get: { Double(radio.volume) },
                    set: { radio.volume = Float($0) }
                ),
                range: 0...1,
                trackColor: Color(red: 0.47, green: 0.55, blue: 1.0).opacity(0.22),
                fillGradient: LinearGradient(
                    colors: [AmperePalette.neonViolet.opacity(0.5), AmperePalette.neonCyan],
                    startPoint: .leading,
                    endPoint: .trailing
                ),
                thumbGradient: LinearGradient(
                    colors: [AmperePalette.neonCyan, AmperePalette.neonMagenta],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .frame(height: 16)
        }
        .padding(.horizontal, 2)
    }

    private var actionsRow: some View {
        let isFaved = radio.selectedStation.map { radio.isFavorite($0) } ?? false
        return HStack(spacing: 4) {
            // ★ Add favorite / Remove
            Button {
                if let selected = radio.selectedStation {
                    radio.toggleFavorite(selected)
                }
            } label: {
                HStack(spacing: 4) {
                    Text("★")
                        .font(.system(size: 11))
                        .foregroundStyle(isFaved ? AmperePalette.neonMagenta : AmperePalette.textDim)
                        .shadow(color: isFaved ? AmperePalette.neonMagenta.opacity(0.6) : .clear, radius: 4)
                    Text(isFaved ? "REMOVE" : "ADD FAVORITE")
                        .lineLimit(1)
                }
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.4)
                .foregroundStyle(isFaved ? AmperePalette.textPrimary : AmperePalette.textDim)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isFaved ? AmperePalette.neonMagenta.opacity(0.10) : Color.white.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(
                            isFaved ? AmperePalette.neonMagenta.opacity(0.45) : AmperePalette.stroke,
                            lineWidth: 1
                        )
                )
            }
            .buttonStyle(.plain)
            .disabled(radio.selectedStation == nil)
            .opacity(radio.selectedStation == nil ? 0.45 : 1.0)

            // Send to player
            Button {
                if radio.selectedStation != nil {
                    radio.playSelectedStation()
                }
            } label: {
                Text("SEND TO PLAYER")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.4)
                    .lineLimit(1)
                    .foregroundStyle(AmperePalette.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(radio.selectedStation == nil)
            .opacity(radio.selectedStation == nil ? 0.45 : 1.0)

            // Station site
            Button {
                let target = radio.selectedStation?.homepage.flatMap(URL.init(string:))
                    ?? URL(string: "https://www.radio-browser.info/")!
                #if os(macOS)
                NSWorkspace.shared.open(target)
                #endif
            } label: {
                Text("STATION SITE")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.4)
                    .lineLimit(1)
                    .foregroundStyle(AmperePalette.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var quickRow: some View {
        HStack(spacing: 4) {
            Button {
                Task { await radio.feelingLucky() }
            } label: {
                Text("✦ LUCKY")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(Color(red: 0.847, green: 1.0, blue: 0.604)) // #d8ff9a
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(AmperePalette.neonLime.opacity(0.08))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(AmperePalette.neonLime.opacity(0.35), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            Button {
                Task { await radio.findSimilar() }
            } label: {
                Text("SIMILAR")
                    .font(.system(size: 9, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(AmperePalette.textDim)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.white.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(radio.selectedStation == nil)
            .opacity(radio.selectedStation == nil ? 0.45 : 1.0)
        }
    }

    private var tryNextButton: some View {
        Button {
            radio.playNextStation()
        } label: {
            Text("TRY NEXT STATION")
                .font(.system(size: 9, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(Color(red: 1.0, green: 0.70, blue: 0.75))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(AmperePalette.danger.opacity(0.08))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AmperePalette.danger.opacity(0.45), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var searchFormRow: some View {
        HStack(spacing: 8) {
            ZStack(alignment: .leading) {
                if radio.searchQuery.isEmpty {
                    Text(radio.activeSource.searchPlaceholder)
                        .font(.system(size: 11))
                        .foregroundStyle(AmperePalette.textDim.opacity(0.75))
                        .padding(.horizontal, 8)
                        .allowsHitTesting(false)
                }
                TextField("", text: $radio.searchQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(AmperePalette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .onSubmit {
                        Task { await radio.performSearch() }
                    }
            }
            .background(
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.black.opacity(0.35))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(AmperePalette.stroke, lineWidth: 1)
            )

            Button {
                Task { await radio.performSearch() }
            } label: {
                Text("SEARCH")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(AmperePalette.textDim)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.white.opacity(0.03))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
        }
    }

    private var discoverRow: some View {
        HStack(spacing: 8) {
            // Custom Dark Menu for Radio Source
            Menu {
                ForEach(RadioCatalogClient.Source.allCases, id: \.self) { src in
                    Button(src.label) {
                        Task { await radio.setSource(src) }
                    }
                }
            } label: {
                HStack {
                    Text(radio.activeSource.label)
                        .font(.system(size: 11))
                        .foregroundStyle(AmperePalette.textPrimary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(AmperePalette.textDim)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7)
                        .fill(Color.black.opacity(0.35))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            // Custom Dark Menu for Country (when Radio Browser is selected)
            if radio.activeSource == .radioBrowser {
                let currentCountryLabel = RadioCatalogClient.countryOptions
                    .first(where: { $0.code == radio.activeCountry })?.label ?? "Anywhere"

                Menu {
                    ForEach(RadioCatalogClient.countryOptions) { opt in
                        Button(opt.label) {
                            radio.activeCountry = opt.code
                        }
                    }
                } label: {
                    HStack {
                        Text(currentCountryLabel)
                            .font(.system(size: 11))
                            .foregroundStyle(AmperePalette.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(AmperePalette.textDim)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color.black.opacity(0.35))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var genreChipsSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("GENRES")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(1.3)
                    .foregroundStyle(AmperePalette.textDim)

                if !radio.activeGenre.isEmpty {
                    Button {
                        radio.selectGenre(radio.activeGenre)
                    } label: {
                        HStack(spacing: 4) {
                            Text(radio.activeGenre)
                                .font(.system(size: 10, weight: .medium))
                            Text("×")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(Color(red: 0.722, green: 1.0, blue: 0.961)) // #b8fff5
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(
                            Capsule()
                                .fill(AmperePalette.neonCyan.opacity(0.12))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(AmperePalette.neonCyan.opacity(0.5), lineWidth: 1)
                        )
                        .shadow(color: AmperePalette.neonCyan.opacity(0.18), radius: 5)
                    }
                    .buttonStyle(.plain)
                    .help("Clear selected genre")
                }

                Spacer()

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        radio.toggleGenresCollapsed()
                    }
                } label: {
                    Text(radio.genresCollapsed ? "SHOW" : "HIDE")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(AmperePalette.neonCyan)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(AmperePalette.neonCyan.opacity(0.07))
                        )
                }
                .buttonStyle(.plain)
            }
            .frame(minHeight: 20)

            if !radio.genresCollapsed {
                ScrollView(.vertical, showsIndicators: true) {
                    GenreFlowLayout(spacing: 6) {
                        ForEach(radio.availableGenres, id: \.self) { tag in
                            let isSelected = radio.activeGenre == tag
                            Button {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    radio.selectGenre(tag)
                                }
                            } label: {
                                Text(tag)
                                    .font(.system(size: 10))
                                    .tracking(0.5)
                                    .foregroundStyle(
                                        isSelected
                                            ? Color(red: 0.722, green: 1.0, blue: 0.961) // #b8fff5
                                            : AmperePalette.textDim
                                    )
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        Capsule()
                                            .fill(
                                                isSelected
                                                    ? AmperePalette.neonCyan.opacity(0.12)
                                                    : Color.white.opacity(0.03)
                                            )
                                    )
                                    .overlay(
                                        Capsule()
                                            .strokeBorder(
                                                isSelected
                                                    ? AmperePalette.neonCyan.opacity(0.5)
                                                    : AmperePalette.stroke,
                                                lineWidth: 1
                                            )
                                    )
                                    .shadow(
                                        color: isSelected ? AmperePalette.neonCyan.opacity(0.18) : .clear,
                                        radius: 5
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .frame(maxHeight: 74)
            }
        }
    }

    private var tabPickerSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                ForEach(RadioController.Tab.allCases, id: \.self) { tab in
                    let isActive = radio.activeTab == tab
                    Button {
                        radio.setTab(tab)
                        if tab == .browse && radio.browseStations.isEmpty {
                            Task { await radio.loadTopStations() }
                        }
                    } label: {
                        Text(tab.rawValue.uppercased())
                            .font(.system(size: 9, weight: .medium))
                            .tracking(0.9)
                            .foregroundStyle(
                                isActive
                                    ? Color(red: 0.722, green: 1.0, blue: 0.961)
                                    : AmperePalette.textDim
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(
                                        isActive
                                            ? AmperePalette.neonCyan.opacity(0.10)
                                            : Color.white.opacity(0.03)
                                    )
                            )
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        isActive
                                            ? AmperePalette.neonCyan.opacity(0.40)
                                            : AmperePalette.stroke,
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text(radio.listLabel.uppercased())
                .font(.system(size: 10, weight: .medium))
                .tracking(1.8)
                .foregroundStyle(AmperePalette.textDim)
                .padding(.top, 2)
        }
    }

    private var stationListSection: some View {
        Group {
            if radio.currentStationList.isEmpty {
                VStack {
                    Spacer()
                    Text(emptyListMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(AmperePalette.textDim)
                        .multilineTextAlignment(.center)
                        .padding(16)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                        .foregroundStyle(AmperePalette.stroke)
                )
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(spacing: 4) {
                        ForEach(radio.currentStationList) { station in
                            let isSelected = radio.selectedStation?.id == station.id
                            let isFaved = radio.isFavorite(station)

                            HStack(spacing: 4) {
                                // Station card (.station-item)
                                Button {
                                    radio.selectAndPlay(station)
                                } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(station.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(AmperePalette.textPrimary)
                                            .lineLimit(1)
                                        Text(stationSubtitle(for: station))
                                            .font(.system(size: 10))
                                            .foregroundStyle(AmperePalette.textDim)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .background(
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(
                                                isSelected
                                                    ? AnyShapeStyle(
                                                        LinearGradient(
                                                            colors: [
                                                                AmperePalette.neonCyan.opacity(0.10),
                                                                AmperePalette.neonMagenta.opacity(0.10)
                                                            ],
                                                            startPoint: .topLeading,
                                                            endPoint: .bottomTrailing
                                                        )
                                                    )
                                                    : AnyShapeStyle(Color.white.opacity(0.03))
                                            )
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(
                                                isSelected
                                                    ? (radio.isPlaying ? AmperePalette.neonCyan.opacity(0.45) : AmperePalette.neonMagenta.opacity(0.45))
                                                    : Color.clear,
                                                lineWidth: 1
                                            )
                                    )
                                    .shadow(
                                        color: isSelected ? AmperePalette.neonMagenta.opacity(0.12) : .clear,
                                        radius: 6
                                    )
                                }
                                .buttonStyle(.plain)

                                // Separate Star Button (.station-star)
                                Button {
                                    radio.toggleFavorite(station)
                                } label: {
                                    Image(systemName: "star.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(
                                            isFaved
                                                ? AmperePalette.neonMagenta
                                                : AmperePalette.textDim.opacity(0.55)
                                        )
                                        .frame(width: 34, height: 38)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10)
                                                .fill(
                                                    isFaved
                                                        ? AmperePalette.neonMagenta.opacity(0.10)
                                                        : Color.white.opacity(0.03)
                                                )
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .strokeBorder(
                                                    isFaved
                                                        ? AmperePalette.neonMagenta.opacity(0.40)
                                                        : Color.clear,
                                                    lineWidth: 1
                                                )
                                        )
                                        .shadow(
                                            color: isFaved ? AmperePalette.neonMagenta.opacity(0.18) : .clear,
                                            radius: 5
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var emptyListMessage: String {
        switch radio.activeTab {
        case .browse:
            return "Search, pick a genre, or press ✦ Lucky"
        case .recent:
            return "Stations you play show up here"
        case .favorites:
            return "No favorites"
        }
    }

    private func stationSubtitle(for station: Station) -> String {
        let genreText = radio.genreLabel(for: station)
        var extraParts: [String] = []
        if !station.codec.isEmpty { extraParts.append(station.codec) }
        if station.bitrate > 0 { extraParts.append("\(station.bitrate)k") }
        let extra = extraParts.isEmpty ? "" : " · \(extraParts.joined(separator: " "))"
        return "\(station.network) · \(genreText)\(extra)"
    }
}

/// Isolated status/buffer capsule so periodic `bufferSeconds` / `bufferFill` updates
/// only re-render this tiny pill instead of the entire `RadioSidebarView` station list.
private struct RadioStatusPillView: View {
    let radio: RadioController

    var body: some View {
        let showMeter = radio.status.showsBuffer
        Text(statusPillText)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .tracking(1.3)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                ZStack {
                    Capsule().fill(statusBackground)
                    if showMeter && radio.bufferFill > 0.01 {
                        Capsule()
                            .fill(bufferFillColor)
                            .scaleEffect(x: radio.bufferFill, y: 1, anchor: .leading)
                    }
                }
            }
            .foregroundStyle(statusForeground)
            .clipShape(Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(statusBorder, lineWidth: 1)
            )
    }

    private var statusPillText: String {
        guard radio.status.showsBuffer else {
            return radio.status.displayText.uppercased()
        }
        let label = radio.status.isLive ? "LIVE" : "BUFFER"
        return String(format: "%@ %.1fs · min %.0fs", label, radio.bufferSeconds, radio.bufferTarget)
    }

    private var bufferFillColor: Color {
        if radio.bufferSeconds < 0.5 {
            return AmperePalette.danger.opacity(0.55)
        }
        return AmperePalette.neonCyan.opacity(0.35)
    }

    private var statusBackground: Color {
        if radio.status.isLive {
            return AmperePalette.neonCyan.opacity(0.12)
        } else if radio.status.isError {
            return AmperePalette.danger.opacity(0.12)
        }
        return Color.clear
    }

    private var statusForeground: Color {
        if radio.status.isLive {
            return Color(red: 0.722, green: 1.0, blue: 0.961)
        } else if radio.status.isError {
            return Color(red: 1.0, green: 0.816, blue: 0.847)
        }
        return AmperePalette.textDim
    }

    private var statusBorder: Color {
        if radio.status.isLive {
            return AmperePalette.neonCyan.opacity(0.45)
        } else if radio.status.isError {
            return AmperePalette.danger.opacity(0.45)
        }
        return AmperePalette.stroke
    }
}

// MARK: - Right Library Panel (#library-panel)

struct LibrarySidebarView: View {
    @Bindable var player: LocalPlayer
    @Bindable var radio: RadioController

    @State private var folderPath: String = ""
    @State private var filterText: String = ""
    @State private var sortMode: SortMode = .name

    enum SortMode: String, CaseIterable {
        case name = "Name"
        case path = "Path"
        case artist = "Folder"
    }

    private var filteredQueue: [Track] {
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = q.isEmpty
            ? player.queue
            : player.queue.filter {
                $0.title.lowercased().contains(q) || $0.artist.lowercased().contains(q)
            }
        switch sortMode {
        case .name:
            return base.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        case .path:
            return base.sorted { $0.url.path.localizedCaseInsensitiveCompare($1.url.path) == .orderedAscending }
        case .artist:
            return base.sorted { $0.artist.localizedCaseInsensitiveCompare($1.artist) == .orderedAscending }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LOCAL FILES")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(2.2)
                        .foregroundStyle(AmperePalette.neonCyan.opacity(0.9))
                    Text("Library")
                        .font(.system(size: 16, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.white, AmperePalette.neonMagenta],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                Spacer()
                Text(player.queue.isEmpty ? "IDLE" : "\(player.queue.count) TRACKS")
                    .font(.system(size: 10, weight: .medium))
                    .tracking(1.3)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .foregroundStyle(AmperePalette.textDim)
                    .overlay(Capsule().strokeBorder(AmperePalette.stroke, lineWidth: 1))
            }

            Text(folderPath.isEmpty ? "No folder selected" : folderPath)
                .font(.system(size: 11))
                .foregroundStyle(AmperePalette.textDim)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.28)))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AmperePalette.stroke, lineWidth: 1))

            HStack(spacing: 8) {
                Button {
                    chooseLibraryFolder()
                } label: {
                    Text("CHOOSE FOLDER")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(AmperePalette.textDim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.03)))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AmperePalette.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    guard !folderPath.isEmpty else { return }
                    let url = URL(fileURLWithPath: folderPath)
                    Task {
                        if let scan = try? LibraryScanner.scanURLs(in: url) {
                            await player.openURLs(scan.urls, replaceQueue: true, autoplay: false)
                        }
                    }
                } label: {
                    Text("RE-SCAN")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(AmperePalette.textDim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color.white.opacity(0.03)))
                        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(AmperePalette.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(folderPath.isEmpty)
                .opacity(folderPath.isEmpty ? 0.45 : 1.0)
            }

            HStack(spacing: 8) {
                TextField("Filter tracks…", text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(AmperePalette.textPrimary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AmperePalette.stroke, lineWidth: 1))

                Menu {
                    ForEach(SortMode.allCases, id: \.self) { mode in
                        Button(mode.rawValue) { sortMode = mode }
                    }
                } label: {
                    HStack {
                        Text(sortMode.rawValue)
                            .font(.system(size: 11))
                            .foregroundStyle(AmperePalette.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(AmperePalette.textDim)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(width: 86)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.black.opacity(0.35)))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AmperePalette.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            Text("TRACKS")
                .font(.system(size: 10, weight: .medium))
                .tracking(1.8)
                .foregroundStyle(AmperePalette.textDim)

            ScrollView(.vertical, showsIndicators: true) {
                if filteredQueue.isEmpty {
                    Text("Choose a folder or drop audio files to populate your library")
                        .font(.system(size: 11))
                        .foregroundStyle(AmperePalette.textDim)
                        .multilineTextAlignment(.center)
                        .padding(16)
                        .frame(maxWidth: .infinity)
                        .overlay(
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                                .foregroundStyle(AmperePalette.stroke)
                        )
                } else {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredQueue) { track in
                            let isCurrent = player.currentTrack?.id == track.id
                            Button {
                                radio.stop()
                                try? player.load(track, autoplay: true)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(track.title)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(AmperePalette.textPrimary)
                                        .lineLimit(1)
                                    Text("\(track.artist) · \(StageDeckView.formatTime(track.duration))")
                                        .font(.system(size: 9, design: .monospaced))
                                        .foregroundStyle(AmperePalette.textDim)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(isCurrent ? AmperePalette.neonCyan.opacity(0.12) : Color.white.opacity(0.03))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(isCurrent ? AmperePalette.neonCyan.opacity(0.45) : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Text("Click to queue · scans common audio extensions under the folder you pick.")
                .font(.system(size: 10))
                .foregroundStyle(AmperePalette.textDim.opacity(0.85))
                .lineSpacing(1.5)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.071, green: 0.078, blue: 0.173).opacity(0.92),
                    Color(red: 0.039, green: 0.039, blue: 0.086).opacity(0.85)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(AmperePalette.stroke, lineWidth: 1)
        )
    }

    private func chooseLibraryFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Choose Music Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let folderURL = SecurityScopedAccess.persist(folder)
        folderPath = folderURL.path
        let urls = (try? LibraryScanner.scanURLs(in: folderURL))?.urls ?? []
        let playable = SecurityScopedAccess.persist(urls)
        Task {
            await player.openURLs(playable, replaceQueue: true, autoplay: false)
        }
        #endif
    }
}

// MARK: - Right Stage (#stage: AMPERE PLAYER + EQ + AMPERE Visualizer Scope)

struct StageDeckView: View {
    @Bindable var player: LocalPlayer
    @Bindable var radio: RadioController
    @Binding var libraryPanelOpen: Bool
    @Binding var equalizerOpen: Bool
    @Binding var visualizerOpen: Bool
    @Binding var visualizerMode: VisualizerMode
    @Binding var milkdropPresetIndex: Int
    @Binding var presetNames: [String]
    @Binding var customPresets: [CustomVisualizerPreset]
    @Binding var storedPresetName: String?
    var onToggleFullscreen: () -> Void
    /// True while the fullscreen overlay is covering the deck. The deck's
    /// MilkDrop host then stops rendering, so only one instance is ever drawing
    /// to the GPU (the overlay mounts its own host).
    var concealed: Bool = false

    @State private var isSeeking = false
    @State private var seekSliderValue: Double = 0
    @State private var isDropTargeted = false
    @State private var showingVizDrawer = false
    @State private var presetSearchQuery: String = ""
    @State private var vizImportStatus: String?

    enum VisualizerMode: String, CaseIterable {
        case milkdrop = "MilkDrop"
        case gridScope = "Grid Scope"
    }

    /// Shown until the native Butterchurn host reports its real preset list.
    static let defaultPresetNames: [String] = [
        "Rovastar & Geiss — Acid Ribbon (Default)",
        "Flexi — Predator Spirit Plasma",
        "Geiss — Neon Bioluminescence",
        "Martin — Liquid Emerald Twist",
        "Unchained — Cybernetic Vortex"
    ]

    /// Advances to the next MilkDrop preset, wrapping around the list. Right-click
    /// on the visualizer surface does the same.
    private func advancePreset() {
        let count = max(1, presetNames.count)
        milkdropPresetIndex = (milkdropPresetIndex + 1) % count
    }

    var body: some View {
        ZStack(alignment: .trailing) {
            VStack(spacing: 8) {
                // The player face keeps its natural height. Hiding a neighbour hands
                // the space to the panel that is designed to absorb it.
                playerFacePanel
                if equalizerOpen {
                    // With the scope frame hidden the equalizer takes the freed height
                    // instead of leaving a gap.
                    equalizerFacePanel
                        .frame(maxHeight: visualizerOpen ? nil : .infinity)
                }
                if visualizerOpen {
                    visualizerScopePanel
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(10)

            if showingVizDrawer {
                visualizerDrawerOverlay
                    .padding(12)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .background(
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.141, green: 0.188, blue: 0.231), // #24303b
                        Color(red: 0.078, green: 0.102, blue: 0.129), // #141a21
                        Color(red: 0.063, green: 0.086, blue: 0.110)  // #10161c
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                CornerBoltsOverlay(inset: 8)
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    isDropTargeted ? AmperePalette.neonCyan : Color(red: 0.275, green: 0.333, blue: 0.400),
                    lineWidth: isDropTargeted ? 1.5 : 1
                )
        )
        .shadow(color: .black.opacity(0.35), radius: 14, y: 5)
        .onDrop(of: [.fileURL, .mp3, .mpeg4Audio, .wav, .aiff, .audio], isTargeted: $isDropTargeted) { providers in
            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.fileURL(from: provider) {
                        urls.append(url)
                    }
                }
                if !urls.isEmpty {
                    handleDroppedURLs(urls)
                }
            }
            return true
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFilesRequested)) { _ in
            openAudioFiles()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openAudioFolderRequested)) { _ in
            openAudioFolder()
        }
        .onReceive(NotificationCenter.default.publisher(for: .savePlaylistRequested)) { _ in
            savePlaylist()
        }
        .onReceive(NotificationCenter.default.publisher(for: .loadPlaylistRequested)) { _ in
            loadPlaylist()
        }
        .onReceive(NotificationCenter.default.publisher(for: .openVisualizersRequested)) { _ in
            guard visualizerOpen else { return }
            withAnimation(.easeInOut(duration: 0.18)) { showingVizDrawer = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openFilesFromSystem)) { notification in
            if let urls = notification.object as? [URL] {
                handleDroppedURLs(urls)
            }
        }
        .onOpenURL { url in
            handleDroppedURLs([url])
        }
    }

    // MARK: - Playlists

    /// Writes the current queue (and the playing station) as an `ampere-playlist`
    /// v1 document.
    private func savePlaylist() {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = "Save Playlist"
        panel.nameFieldStringValue = "playlist"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        if FileManager.default.fileExists(atPath: PlaylistStore.directory.path) {
            panel.directoryURL = PlaylistStore.directory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PlaylistStore.save(
                tracks: player.queue,
                radio: radio.isPlaying ? radio.selectedStation : nil,
                to: url
            )
        } catch {
            NSLog("Ampere: save playlist failed: \(error)")
        }
        #endif
    }

    private func loadPlaylist() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Load Playlist"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        if FileManager.default.fileExists(atPath: PlaylistStore.directory.path) {
            panel.directoryURL = PlaylistStore.directory
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let document = try PlaylistStore.load(from: url)
            let tracks = document.tracks
                .compactMap(\.track)
                .filter { FileManager.default.fileExists(atPath: $0.url.path) }
            guard !tracks.isEmpty else { return }
            radio.stop()
            player.setQueue(tracks, autoplay: true)
        } catch {
            NSLog("Ampere: load playlist failed: \(error)")
        }
        #endif
    }

    // MARK: - Panel 1: AMPERE PLAYER (.metal .player-face)

    private var playerFacePanel: some View {
        MetalPanelContainer {
            VStack(spacing: 0) {
                // .metal-bar
                HStack {
                    Spacer()
                    Text("AMPERE PLAYER")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.8)
                        .foregroundStyle(Color(red: 0.835, green: 0.867, blue: 0.902))
                        .shadow(color: .black.opacity(0.65), radius: 0, y: 1)
                    Spacer()
                }
                .frame(height: 26)

                // .lcd display
                let showingRadio = radio.isPlaying
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text("AMPERE")
                                .font(.system(size: 18, weight: .heavy))
                                .tracking(2.4)
                                .foregroundStyle(Color(red: 0.718, green: 0.953, blue: 1.0)) // #b7f3ff
                                .shadow(color: Color(red: 0.31, green: 0.82, blue: 1.0).opacity(0.45), radius: 5)
                            Text(showingRadio ? "Live" : (player.queue.isEmpty ? "Ready" : "File"))
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(1.8)
                                .foregroundStyle(Color(red: 0.435, green: 0.816, blue: 0.918)) // #6fd0ea
                        }

                        Text(
                            showingRadio
                                ? (radio.selectedStation?.name ?? "Online Radio")
                                : (player.currentTrack?.title ?? "Nothing queued")
                        )
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Color(red: 0.847, green: 0.984, blue: 1.0)) // #d8fbff
                        .lineLimit(1)

                        Text(
                            showingRadio
                                ? (radio.streamTitle ?? radio.selectedStation?.network ?? "Internet radio")
                                : (player.lastError ?? player.currentTrack?.artist ?? "Drop audio here, or send a station over from the radio.")
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.435, green: 0.745, blue: 0.831)) // #6fbed4
                        .lineLimit(1)

                        if showingRadio {
                            HStack(spacing: 4) {
                                Text("Live")
                                Text("/").opacity(0.55)
                                Text("Stream")
                            }
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .tracking(0.8)
                            .foregroundStyle(Color(red: 0.604, green: 0.910, blue: 1.0)) // #9ae8ff
                            .padding(.top, 3)
                        } else if player.state == .playing {
                            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                                let elapsed = isSeeking ? seekSliderValue : player.currentTime
                                let total = player.duration
                                HStack(spacing: 4) {
                                    Text(Self.formatTime(elapsed))
                                    Text("/").opacity(0.55)
                                    Text(total > 0 ? Self.formatTime(total) : "—")
                                }
                                .font(.system(size: 13, weight: .medium).monospacedDigit())
                                .tracking(0.8)
                                .foregroundStyle(Color(red: 0.604, green: 0.910, blue: 1.0)) // #9ae8ff
                                .padding(.top, 3)
                            }
                        } else {
                            let elapsed = isSeeking ? seekSliderValue : player.currentTime
                            let total = player.duration
                            HStack(spacing: 4) {
                                Text(Self.formatTime(elapsed))
                                Text("/").opacity(0.55)
                                Text(total > 0 ? Self.formatTime(total) : "—")
                            }
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .tracking(0.8)
                            .foregroundStyle(Color(red: 0.604, green: 0.910, blue: 1.0)) // #9ae8ff
                            .padding(.top, 3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    // Right-side 16-bar LED spectrum (#player-spectrum)
                    LCDSpectrumBarsView(graph: player.graph)
                        .frame(width: 156, height: 68)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.027, green: 0.082, blue: 0.122), // #07151f
                            Color(red: 0.016, green: 0.063, blue: 0.094), // #041018
                            Color(red: 0.027, green: 0.094, blue: 0.125)  // #071820
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color(red: 0.086, green: 0.220, blue: 0.290), lineWidth: 1) // #16384a
                )
                .padding(.horizontal, 8)
                .padding(.bottom, 8)

                // .transport-row
                HStack(spacing: 12) {
                    let isPlayingAny = radio.isPlaying || player.state == .playing
                    HStack(spacing: 6) {
                        MetalTransportButton(systemImage: "backward.end.fill", width: 36, isMain: false, isPlaying: false) {
                            if radio.isPlaying || (radio.selectedStation != nil && player.state != .playing) {
                                radio.playPreviousStation()
                            } else {
                                player.previousTrack()
                            }
                        }

                        MetalTransportButton(
                            systemImage: isPlayingAny ? "pause.fill" : "play.fill",
                            width: 42,
                            isMain: true,
                            isPlaying: isPlayingAny
                        ) {
                            if radio.isPlaying {
                                radio.stop()
                            } else if player.queue.isEmpty, radio.selectedStation != nil {
                                radio.playSelectedStation()
                            } else if player.queue.isEmpty {
                                openAudioFiles()
                            } else {
                                player.togglePlayPause()
                            }
                        }

                        MetalTransportButton(systemImage: "stop.fill", width: 36, isMain: false, isPlaying: false) {
                            radio.stop()
                            player.stop()
                        }

                        MetalTransportButton(systemImage: "forward.end.fill", width: 36, isMain: false, isPlaying: false) {
                            if radio.isPlaying {
                                radio.playNextStation()
                            } else {
                                player.nextTrack()
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        Text("VOLUME")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(1.4)
                            .foregroundStyle(Color(red: 0.773, green: 0.816, blue: 0.859))
                        NeonHorizontalSlider(
                            value: Binding(
                                get: { Double(player.volume) },
                                set: {
                                    player.volume = Float($0)
                                    radio.volume = Float($0)
                                }
                            ),
                            range: 0...1,
                            trackColor: Color.black.opacity(0.45),
                            fillGradient: LinearGradient(
                                colors: [
                                    Color(red: 0.478, green: 0.875, blue: 1.0),
                                    Color(red: 0.478, green: 0.875, blue: 1.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            thumbGradient: LinearGradient(
                                colors: [
                                    Color(red: 0.65, green: 0.92, blue: 1.0),
                                    Color(red: 0.35, green: 0.78, blue: 0.98)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .frame(height: 16)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)

                // .player-seek
                if player.state == .playing && !radio.isPlaying {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        seekBarRow
                    }
                } else {
                    seekBarRow
                }
            }
        }
    }

    private var seekBarRow: some View {
        let total = max(player.duration, 0)
        let current = isSeeking ? seekSliderValue : min(player.currentTime, total)
        return NeonHorizontalSlider(
            value: Binding(
                get: { (total > 0 && !radio.isPlaying) ? current / total : 0 },
                set: { normalized in
                    guard total > 0, !radio.isPlaying else { return }
                    isSeeking = true
                    seekSliderValue = normalized * total
                    player.seek(to: seekSliderValue)
                    isSeeking = false
                }
            ),
            range: 0...1,
            trackColor: Color.white.opacity(0.22),
            fillGradient: LinearGradient(
                colors: [
                    Color(red: 0.478, green: 0.875, blue: 1.0),
                    Color(red: 0.478, green: 0.875, blue: 1.0)
                ],
                startPoint: .leading,
                endPoint: .trailing
            ),
            thumbGradient: LinearGradient(
                colors: [Color(white: 0.82), Color(white: 0.62)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .frame(height: 14)
        .disabled(total <= 0 || radio.isPlaying)
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }

    // MARK: - Panel 2: Equalizer (#eq-panel .metal .eq-face)

    private var equalizerFacePanel: some View {
        let graph = player.graph
        return MetalPanelContainer(fillsAvailableSpace: !visualizerOpen) {
            VStack(spacing: 4) {
                // .metal-bar
                HStack(spacing: 8) {
                    Text("EQ")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(Color(red: 0.616, green: 1.0, blue: 0.878)) // #9dffe0
                    Spacer()
                    Text("AMPERE SOUND SYSTEM")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.8)
                        .foregroundStyle(Color(red: 0.835, green: 0.867, blue: 0.902))
                    Spacer()
                    HStack(spacing: 6) {
                        MetalMiniButton(label: graph.currentPresetName.uppercased(), isOn: false) {
                            graph.cycleEQPreset()
                        }
                        MetalMiniButton(label: graph.eqEnabled ? "ON" : "OFF", isOn: graph.eqEnabled) {
                            graph.eqEnabled.toggle()
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 26)

                // .eq-faders (PRE + 9 frequency bands)
                HStack(alignment: .bottom, spacing: 4) {
                    VerticalEQFader(
                        label: "PRE",
                        color: AmperePalette.eqColors[0],
                        value: Binding(
                            get: { graph.preampSlider },
                            set: { graph.preampSlider = $0 }
                        )
                    )

                    ForEach(0..<9, id: \.self) { index in
                        VerticalEQFader(
                            label: AudioGraph.eqLabels[index],
                            color: AmperePalette.eqColors[index + 1],
                            value: Binding(
                                get: { graph.bandSliders[index] },
                                set: { graph.bandSliders[index] = $0 }
                            )
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
                .opacity(graph.eqEnabled ? 1.0 : 0.42)
            }
        }
    }

    // MARK: - Panel 3: AMPERE Visualizer Scope (.metal .scope-frame)

    private var visualizerScopePanel: some View {
        MetalPanelContainer(fillsAvailableSpace: true) {
            VStack(spacing: 0) {
                // .metal-bar .scope-brand
                HStack {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color(red: 0.91, green: 0.98, blue: 1.0), Color(red: 0.29, green: 0.78, blue: 1.0)],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .shadow(color: AmperePalette.neonCyan.opacity(0.8), radius: 3)
                    Spacer()
                    Text("AMPERE")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.8)
                        .foregroundStyle(Color(red: 0.843, green: 0.965, blue: 1.0))
                        .shadow(color: AmperePalette.neonCyan.opacity(0.45), radius: 4)
                    Spacer()
                    MetalMiniButton(label: "VISUALIZERS", isOn: showingVizDrawer) {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showingVizDrawer.toggle()
                        }
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)

                // Scope Viewport (#app / .scope-idle / #grid-visualizer)
                ScopeVisualizerViewport(
                    graph: player.graph,
                    isPlaying: !concealed && (radio.isPlaying || player.state == .playing),
                    mode: visualizerMode,
                    presetIndex: milkdropPresetIndex,
                    customPresets: customPresets,
                    onPresetNames: { names in
                        guard !names.isEmpty else { return }
                        presetNames = names
                        if let stored = storedPresetName,
                           let index = names.firstIndex(of: stored) {
                            milkdropPresetIndex = index
                        } else {
                            milkdropPresetIndex = min(milkdropPresetIndex, names.count - 1)
                            storedPresetName = names[milkdropPresetIndex]
                        }
                    },
                    onNextPreset: { advancePreset() },
                    onToggleFullscreen: { onToggleFullscreen() }
                )
                .clipShape(RoundedRectangle(cornerRadius: 2))
                .help("Double-click for fullscreen · right-click for the next preset")
                .overlay(
                    RoundedRectangle(cornerRadius: 2)
                        .strokeBorder(Color(red: 0.027, green: 0.043, blue: 0.063), lineWidth: 1)
                )
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }
        }
    }

    // MARK: - Visualizers Drawer (#viz-drawer from src/index.html)

    private var visualizerDrawerOverlay: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("MILKDROP")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(2.2)
                        .foregroundStyle(AmperePalette.neonCyan.opacity(0.9))
                    Text("Visualizers")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.white, AmperePalette.neonMagenta],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                }
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showingVizDrawer = false
                    }
                } label: {
                    Text("CLOSE")
                        .font(.system(size: 10, weight: .semibold))
                        .tracking(0.6)
                        .foregroundStyle(AmperePalette.textDim)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AmperePalette.stroke, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                ForEach(VisualizerMode.allCases, id: \.self) { mode in
                    let active = visualizerMode == mode
                    Button {
                        visualizerMode = mode
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(active ? Color(red: 0.77, green: 0.98, blue: 1.0) : AmperePalette.textDim)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(active ? AmperePalette.neonCyan.opacity(0.12) : Color.white.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(active ? AmperePalette.neonCyan.opacity(0.45) : AmperePalette.stroke, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Choose a MilkDrop preset, add your own .milk/.json file, or switch to a live grid scope.")
                .font(.system(size: 11))
                .foregroundStyle(AmperePalette.textDim)

            if visualizerMode == .milkdrop {
                HStack(spacing: 6) {
                    Button {
                        importCustomVisualizers()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                            Text("ADD .MILK / .JSON")
                                .font(.system(size: 10, weight: .bold))
                                .tracking(0.6)
                        }
                        .foregroundStyle(Color(red: 0.77, green: 0.98, blue: 1.0))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 8).fill(AmperePalette.neonCyan.opacity(0.12)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(AmperePalette.neonCyan.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .help("Import one or more MilkDrop (.milk) or Butterchurn (.json) presets")
                }

                if let vizImportStatus {
                    Text(vizImportStatus)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AmperePalette.neonLime)
                        .lineLimit(2)
                }

                let customByName = Dictionary(uniqueKeysWithValues: customPresets.map { ($0.name, $0) })

                ScrollView(.vertical, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(presetNames.indices, id: \.self) { idx in
                            let name = presetNames[idx]
                            let isCurrent = milkdropPresetIndex == idx
                            let custom = customByName[name]
                            HStack(spacing: 4) {
                                Button {
                                    milkdropPresetIndex = idx
                                } label: {
                                    HStack(spacing: 6) {
                                        if custom != nil {
                                            Text("CUSTOM")
                                                .font(.system(size: 8, weight: .bold))
                                                .tracking(0.6)
                                                .foregroundStyle(AmperePalette.neonCyan)
                                                .padding(.horizontal, 4)
                                                .padding(.vertical, 1)
                                                .background(RoundedRectangle(cornerRadius: 3).fill(AmperePalette.neonCyan.opacity(0.14)))
                                        }
                                        Text(name)
                                            .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                                            .foregroundStyle(isCurrent ? Color(red: 0.91, green: 0.98, blue: 1.0) : AmperePalette.textPrimary)
                                            .lineLimit(1)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(isCurrent ? Color(red: 0.275, green: 0.745, blue: 1.0).opacity(0.18) : Color.clear)
                                    )
                                }
                                .buttonStyle(.plain)

                                if let custom {
                                    Button {
                                        removeCustomVisualizer(custom)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(AmperePalette.textDim)
                                            .frame(width: 22, height: 22)
                                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.04)))
                                    }
                                    .buttonStyle(.plain)
                                    .help("Remove custom visualizer")
                                }
                            }
                        }
                    }
                }
            } else {
                Spacer()
            }
        }
        .padding(14)
        .frame(width: 320)
        .frame(maxHeight: .infinity)
        .background(Color(red: 0.031, green: 0.039, blue: 0.086).opacity(0.95))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(AmperePalette.stroke, lineWidth: 1))
        .shadow(color: AmperePalette.neonCyan.opacity(0.14), radius: 24)
    }

    /// `NSOpenPanel` URLs stay readable. SwiftUI's file importer revokes access
    /// when its callback returns, which left the track name on screen and the
    /// file unplayable.
    private func openAudioFiles() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Open Audio Files"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        // Do not filter by UTType. MP3 is public.mp3, and the open panel greys
        // those files out even though .m4a (public.audio) stays selectable.
        guard panel.runModal() == .OK else { return }
        let urls = SecurityScopedAccess.persist(panel.urls)
        Task {
            radio.stop()
            await player.openURLs(urls, replaceQueue: false, autoplay: true)
        }
        #endif
    }

    private func openAudioFolder() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Open Audio Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let folderURL = SecurityScopedAccess.persist(folder)
        let urls = (try? LibraryScanner.scanURLs(in: folderURL))?.urls ?? []
        let playable = SecurityScopedAccess.persist(urls)
        Task {
            radio.stop()
            await player.openURLs(playable, replaceQueue: true, autoplay: true)
        }
        #endif
    }

    /// Finder hands an MP3 over as `public.mp3` data, not as a file URL, so a
    /// plain URL drop never sees it. `public.file-url` is the reliable type.
    private static func fileURL(from provider: NSItemProvider) async -> URL? {
        if provider.canLoadObject(ofClass: URL.self) {
            let loaded: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { object, _ in
                    continuation.resume(returning: object)
                }
            }
            if let loaded, loaded.isFileURL {
                return loaded.standardizedFileURL
            }
        }

        let identifiers = [
            UTType.fileURL.identifier,
            UTType.mp3.identifier,
            UTType.mpeg4Audio.identifier,
            UTType.audio.identifier
        ]
        for identifier in identifiers where provider.hasItemConformingToTypeIdentifier(identifier) {
            let url: URL? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: identifier, options: nil) { item, _ in
                    if let url = item as? URL {
                        continuation.resume(returning: url.standardizedFileURL)
                    } else if let data = item as? Data {
                        if let string = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           let url = URL(string: string), url.isFileURL {
                            continuation.resume(returning: url.standardizedFileURL)
                        } else if let url = URL(dataRepresentation: data, relativeTo: nil, isAbsolute: true), url.isFileURL {
                            continuation.resume(returning: url.standardizedFileURL)
                        } else {
                            continuation.resume(returning: nil)
                        }
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
            if let url { return url }
        }
        return nil
    }

    private func importCustomVisualizers() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Add Custom Visualizer (.milk or .json)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        importVisualizerURLs(panel.urls)
        #endif
    }

    private func importVisualizerURLs(_ urls: [URL]) {
        var addedNames: [String] = []
        var lastError: String?
        for url in urls where CustomVisualizerStore.isSupported(url: url) {
            do {
                let imported = try CustomVisualizerStore.importFile(from: url)
                addedNames.append(contentsOf: imported.map(\.name))
            } catch {
                lastError = error.localizedDescription
            }
        }
        customPresets = CustomVisualizerStore.loadAll()
        if let firstAdded = addedNames.first {
            visualizerMode = .milkdrop
            storedPresetName = firstAdded
            vizImportStatus = addedNames.count == 1
                ? "Added “\(firstAdded)”"
                : "Added \(addedNames.count) custom visualizers"
        } else if let lastError {
            vizImportStatus = lastError
        }
    }

    private func removeCustomVisualizer(_ preset: CustomVisualizerPreset) {
        try? CustomVisualizerStore.delete(preset)
        customPresets = CustomVisualizerStore.loadAll()
        if storedPresetName == preset.name {
            storedPresetName = nil
            milkdropPresetIndex = 0
        }
        vizImportStatus = "Removed “\(preset.name)”"
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        let urls = SecurityScopedAccess.persist(urls)
        let vizFiles = urls.filter { CustomVisualizerStore.isSupported(url: $0) }
        if !vizFiles.isEmpty {
            importVisualizerURLs(vizFiles)
        }
        Task {
            var audioFiles: [URL] = []
            for url in urls {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    if let scan = try? LibraryScanner.scanURLs(in: url) {
                        audioFiles.append(contentsOf: scan.urls)
                    }
                } else if Track.isSupported(url: url) {
                    audioFiles.append(url)
                }
            }
            if !audioFiles.isEmpty {
                radio.stop()
                await player.openURLs(audioFiles, replaceQueue: false, autoplay: true)
            }
        }
    }

    static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

// MARK: - Reusable Metallic & Neon Components

/// The brushed-metal cabinet every face panel is mounted in.
///
/// `fillsAvailableSpace` picks how the cabinet reports its height. The gradient
/// inside is greedy, so a panel that stacks it *behind* the content accepts
/// whatever height the column offers. Only the panel that should absorb slack
/// wants that: if the player face did it too, hiding the equalizer would stretch
/// the player as well instead of handing the space to the scope frame. With the
/// flag off the cabinet is sized by its content and stays put.
struct MetalPanelContainer<Content: View>: View {
    var fillsAvailableSpace: Bool = false
    @ViewBuilder let content: Content

    var body: some View {
        cabinet
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Color(red: 0.416, green: 0.471, blue: 0.533), lineWidth: 1) // #6a7888
            )
            .shadow(color: .black.opacity(0.28), radius: 7, y: 3)
    }

    @ViewBuilder private var cabinet: some View {
        if fillsAvailableSpace {
            ZStack {
                brushedMetal
                CornerBoltsOverlay(inset: 6)
                content
            }
        } else {
            content
                .background(brushedMetal)
                .background(CornerBoltsOverlay(inset: 6))
        }
    }

    private var brushedMetal: some View {
        LinearGradient(
            stops: [
                .init(color: Color(red: 0.290, green: 0.337, blue: 0.392), location: 0.0), // #4a5664
                .init(color: Color(red: 0.173, green: 0.212, blue: 0.259), location: 0.12), // #2c3642
                .init(color: Color(red: 0.137, green: 0.169, blue: 0.204), location: 1.0)  // #232b34
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

struct CornerBoltsOverlay: View {
    let inset: CGFloat

    var body: some View {
        GeometryReader { geo in
            let bolt = Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.77, green: 0.81, blue: 0.85),
                            Color(red: 0.11, green: 0.14, blue: 0.18)
                        ],
                        center: .center,
                        startRadius: 0,
                        endRadius: 2.6
                    )
                )
                .frame(width: 4.5, height: 4.5)

            bolt.position(x: inset, y: inset)
            bolt.position(x: geo.size.width - inset, y: inset)
        }
        .allowsHitTesting(false)
    }
}

struct MetalTransportButton: View {
    let systemImage: String
    let width: CGFloat
    let isMain: Bool
    let isPlaying: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(
                    isMain
                        ? (isPlaying ? .white : Color(red: 0.749, green: 0.965, blue: 1.0)) // #bff6ff
                        : Color(red: 0.843, green: 0.906, blue: 0.949) // #d7e7f2
                )
                .frame(width: width, height: 28)
                .background(
                    isMain
                        ? AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    AmperePalette.neonCyan.opacity(0.28),
                                    AmperePalette.neonMagenta.opacity(0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        : AnyShapeStyle(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.361, green: 0.420, blue: 0.486), // #5c6b7c
                                    Color(red: 0.180, green: 0.224, blue: 0.275)  // #2e3946
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(
                            isMain
                                ? AmperePalette.neonCyan.opacity(0.45)
                                : Color(red: 0.545, green: 0.596, blue: 0.659),
                            lineWidth: 1
                        )
                )
                .shadow(
                    color: isMain
                        ? (isPlaying ? AmperePalette.neonMagenta.opacity(0.42) : AmperePalette.neonCyan.opacity(0.28))
                        : .clear,
                    radius: isPlaying ? 9 : 6
                )
        }
        .buttonStyle(.plain)
    }
}

struct MetalMiniButton: View {
    let label: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(
                    isOn
                        ? Color(red: 0.925, green: 0.984, blue: 1.0)
                        : Color(red: 0.843, green: 0.906, blue: 0.949)
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.361, green: 0.420, blue: 0.486),
                            Color(red: 0.180, green: 0.224, blue: 0.275)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(
                            isOn
                                ? Color(red: 0.624, green: 0.875, blue: 1.0)
                                : Color(red: 0.545, green: 0.596, blue: 0.659),
                            lineWidth: 1
                        )
                )
                .shadow(color: isOn ? AmperePalette.neonCyan.opacity(0.35) : .clear, radius: 4)
        }
        .buttonStyle(.plain)
    }
}

struct NeonHorizontalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let trackColor: Color
    let fillGradient: LinearGradient
    let thumbGradient: LinearGradient

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let span = max(0.0001, range.upperBound - range.lowerBound)
            let progress = CGFloat(min(1, max(0, (value - range.lowerBound) / span)))
            let thumbX = progress * (width - 14) + 7

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(trackColor)
                    .frame(height: 5)

                Capsule()
                    .fill(fillGradient)
                    .frame(width: max(5, thumbX), height: 5)

                Circle()
                    .fill(thumbGradient)
                    .frame(width: 14, height: 14)
                    .shadow(color: AmperePalette.neonCyan.opacity(0.45), radius: 4)
                    .position(x: thumbX, y: geo.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let clamped = min(max(0, drag.location.x / width), 1)
                        value = range.lowerBound + Double(clamped) * span
                    }
            )
        }
    }
}

struct VerticalEQFader: View {
    let label: String
    let color: Color
    @Binding var value: Double // 0...100

    var body: some View {
        VStack(spacing: 5) {
            GeometryReader { geo in
                let height = max(1, geo.size.height)
                let progress = CGFloat(min(1, max(0, value / 100.0)))
                let fillHeight = max(6, progress * height)
                let thumbY = height - progress * (height - 14) - 7

                ZStack(alignment: .bottom) {
                    // Dark slot track
                    Capsule()
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 6)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // Colored active bar from bottom
                    Capsule()
                        .fill(color)
                        .frame(width: 6, height: fillHeight)
                        .frame(maxWidth: .infinity, alignment: .bottom)

                    // Circular thumb
                    Circle()
                        .fill(color)
                        .frame(width: 14, height: 14)
                        .shadow(color: color.opacity(0.55), radius: 3)
                        .position(x: geo.size.width / 2, y: thumbY)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            let normalized = 1.0 - min(max(0, drag.location.y / height), 1.0)
                            value = Double(normalized * 100.0)
                        }
                )
            }
            .frame(height: 96)

            Text(label)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.4)
                .foregroundStyle(Color(red: 0.718, green: 0.765, blue: 0.812)) // #b7c3cf
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - LCD Spectrum Bars (#player-spectrum)

// MARK: - Spectrum Bars (#player-spectrum, #compact-spectrum, #grid-visualizer)

/// Shared drawing for the LED bar strips. Bars grow from the baseline with the
/// lime → cyan → blue ramp, so the deck meter, the compact bar and the grid
/// visualizer can never drift apart.
enum SpectrumBarStrip {
    /// #e7ff7a → #3adfff → #1d6cff, tip to base.
    static let ledGradient = Gradient(stops: [
        .init(color: Color(red: 0.906, green: 1.0, blue: 0.478), location: 0.0),
        .init(color: Color(red: 0.227, green: 0.875, blue: 1.0), location: 0.45),
        .init(color: Color(red: 0.114, green: 0.424, blue: 1.0), location: 1.0)
    ])

    static let gridGradient = Gradient(colors: [
        AmperePalette.neonLime,
        AmperePalette.neonCyan,
        Color(red: 0.071, green: 0.486, blue: 1.0)
    ])

    /// Downsamples the log-spaced analysis bands to `count` display bars. The
    /// bands are already logarithmic, so the mapping across them is linear.
    static func levels(_ bars: [Float], count: Int) -> [Float] {
        guard let first = bars.first else {
            return Array(repeating: 0.05, count: count)
        }
        guard bars.count > 1, count > 1 else {
            return Array(repeating: first, count: count)
        }
        let lastBand = Double(bars.count - 1)
        return (0..<count).map { i in
            let position = Double(i) / Double(count - 1) * lastBand
            return bars[Int(position.rounded())]
        }
    }

    static func draw(
        in context: inout GraphicsContext,
        size: CGSize,
        levels: [Float],
        gradient: Gradient,
        gap: CGFloat,
        heightRatio: CGFloat = 1,
        floor: CGFloat = 0.05,
        minimumHeight: CGFloat = 2.5
    ) {
        guard !levels.isEmpty, size.width > 0, size.height > 0 else { return }
        let count = CGFloat(levels.count)
        let barWidth = max(2, (size.width - gap * (count - 1)) / count)

        for (index, value) in levels.enumerated() {
            let level = max(floor, min(0.98, CGFloat(value)))
            let barHeight = max(minimumHeight, level * size.height * heightRatio)
            let rect = CGRect(
                x: CGFloat(index) * (barWidth + gap),
                y: size.height - barHeight,
                width: barWidth,
                height: barHeight
            )
            context.fill(
                Path(rect),
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: rect.midX, y: rect.minY),
                    endPoint: CGPoint(x: rect.midX, y: rect.maxY)
                )
            )
        }
    }
}

/// Native `CALayer`-backed LED spectrum meter used by the deck (#player-spectrum)
/// and compact bar (#compact-spectrum). Subscribes directly to `AudioGraph` so
/// 30 Hz bar updates mutate `CAGradientLayer` frames on the GPU with zero SwiftUI
/// `ViewGraph` or `NSHostingView` layout passes.
#if os(macOS)
struct LCDSpectrumBarsView: NSViewRepresentable {
    let graph: AudioGraph
    var barCount: Int = 16

    func makeNSView(context: Context) -> SpectrumBarsNSView {
        let view = SpectrumBarsNSView(
            barCount: barCount,
            gap: 2,
            cornerRadius: 0,
            minimumHeight: 2.5,
            colors: [
                CGColor(red: 0.906, green: 1.0, blue: 0.478, alpha: 1),
                CGColor(red: 0.227, green: 0.875, blue: 1.0, alpha: 1),
                CGColor(red: 0.114, green: 0.424, blue: 1.0, alpha: 1)
            ],
            locations: [0.0, 0.45, 1.0]
        )
        view.attach(to: graph)
        return view
    }

    func updateNSView(_ nsView: SpectrumBarsNSView, context: Context) {}

    static func dismantleNSView(_ nsView: SpectrumBarsNSView, coordinator: ()) {
        nsView.detach()
    }
}

/// 4-bar live indicator in the title bar pill, backed by `CAGradientLayer` so it
/// avoids attaching a 120 Hz `TimelineView(.animation)` display link to the window.
struct TitleBarLiveBarsView: NSViewRepresentable {
    let graph: AudioGraph

    func makeNSView(context: Context) -> SpectrumBarsNSView {
        let view = SpectrumBarsNSView(
            barCount: 4,
            gap: 2,
            cornerRadius: 1,
            minimumHeight: 3.0,
            colors: [
                CGColor(red: 0.0, green: 0.941, blue: 1.0, alpha: 1),
                CGColor(red: 1.0, green: 0.169, blue: 0.839, alpha: 1)
            ],
            locations: [0.0, 1.0]
        )
        view.attach(to: graph)
        return view
    }

    func updateNSView(_ nsView: SpectrumBarsNSView, context: Context) {}

    static func dismantleNSView(_ nsView: SpectrumBarsNSView, coordinator: ()) {
        nsView.detach()
    }
}

@MainActor
final class SpectrumBarsNSView: NSView {
    private let barCount: Int
    private let gap: CGFloat
    private let minimumHeight: CGFloat
    private var barLayers: [CAGradientLayer] = []
    private weak var graph: AudioGraph?
    private var observerToken: UUID?
    private var lastLevels: [Float]

    init(
        barCount: Int,
        gap: CGFloat,
        cornerRadius: CGFloat,
        minimumHeight: CGFloat,
        colors: [CGColor],
        locations: [NSNumber]
    ) {
        self.barCount = barCount
        self.gap = gap
        self.minimumHeight = minimumHeight
        self.lastLevels = Array(repeating: 0.05, count: barCount)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        for _ in 0..<barCount {
            let bar = CAGradientLayer()
            bar.colors = colors
            bar.locations = locations
            bar.startPoint = CGPoint(x: 0.5, y: 1.0)
            bar.endPoint = CGPoint(x: 0.5, y: 0.0)
            bar.cornerRadius = cornerRadius
            bar.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    func attach(to graph: AudioGraph) {
        detach()
        self.graph = graph
        observerToken = graph.addAnalysisObserver(needsTimeDomain: false) { [weak self, weak graph] _ in
            MainActor.assumeIsolated {
                guard let self, let graph else { return }
                self.updateBars(from: graph.spectrumBars)
            }
        }
        updateBars(from: graph.spectrumBars)
    }

    func detach() {
        if let token = observerToken, let graph {
            graph.removeAnalysisObserver(token)
        }
        observerToken = nil
        graph = nil
    }

    override func layout() {
        super.layout()
        applyFrames(levels: lastLevels)
    }

    private func updateBars(from source: [Float]) {
        guard let window, window.isVisible, !window.isMiniaturized,
              window.occlusionState.contains(.visible), !isHiddenOrHasHiddenAncestor else {
            return
        }
        let levels = SpectrumBarStrip.levels(source, count: barCount)
        lastLevels = levels
        applyFrames(levels: levels)
    }

    private func applyFrames(levels: [Float]) {
        let size = bounds.size
        guard size.width > 0, size.height > 0, !barLayers.isEmpty else { return }
        let count = CGFloat(barCount)
        let barWidth = max(2, (size.width - gap * (count - 1)) / count)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var i = 0
        while i < barCount {
            let level = max(CGFloat(0.05), min(CGFloat(0.98), CGFloat(levels[i])))
            let barHeight = max(minimumHeight, level * size.height)
            barLayers[i].frame = CGRect(
                x: CGFloat(i) * (barWidth + gap),
                y: 0,
                width: barWidth,
                height: barHeight
            )
            i &+= 1
        }
        CATransaction.commit()
    }
}
#else
struct LCDSpectrumBarsView: View {
    let graph: AudioGraph
    var barCount: Int = 16

    var body: some View {
        let levels = SpectrumBarStrip.levels(graph.spectrumBars, count: barCount)
        Canvas { context, size in
            SpectrumBarStrip.draw(
                in: &context,
                size: size,
                levels: levels,
                gradient: SpectrumBarStrip.ledGradient,
                gap: 2
            )
        }
    }
}

struct TitleBarLiveBarsView: View {
    let graph: AudioGraph

    var body: some View {
        LCDSpectrumBarsView(graph: graph, barCount: 4)
    }
}
#endif

// MARK: - Main Scope Visualizer Viewport (.scope-idle & Butterchurn MilkDrop / Grid Scope)

struct ScopeVisualizerViewport: View {
    let graph: AudioGraph
    let isPlaying: Bool
    let mode: StageDeckView.VisualizerMode
    let presetIndex: Int
    var customPresets: [CustomVisualizerPreset] = []
    var onPresetNames: ([String]) -> Void = { _ in }
    var onNextPreset: () -> Void = {}
    var onToggleFullscreen: () -> Void = {}

    private var useButterchurn: Bool {
        // Kept mounted for the whole time MilkDrop is the selected mode so
        // play/pause never tears down and reloads the engine.
        // Rendering itself is gated on playback inside the web view.
        mode == .milkdrop && ButterchurnVisualizerView.isAvailable
    }

    var body: some View {
        ZStack {
            if useButterchurn {
                // Stays mounted so play/pause never reloads the engine, but it
                // only renders while audio is playing.
                ButterchurnVisualizerView(
                    graph: graph,
                    isPlaying: isPlaying,
                    presetIndex: presetIndex,
                    customPresets: customPresets,
                    onPresetNames: onPresetNames
                )
                .opacity(isPlaying ? 1 : 0)
            }
            if !useButterchurn || !isPlaying {
                nativeCanvas
            }
        }
        .background(Color.black)
        .clipped()
        .overlay {
            VisualizerClickOverlay(
                onNextPreset: onNextPreset,
                onToggleFullscreen: onToggleFullscreen
            )
        }
    }

    private var nativeCanvas: some View {
        TimelineView(.periodic(from: .now, by: isPlaying ? 1.0 / 30.0 : 1.0 / 15.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate

            Canvas { context, size in
                let fullRect = CGRect(origin: .zero, size: size)

                // Background (#061018) + radial glow (.scope-idle / #grid-visualizer)
                context.fill(Path(fullRect), with: .color(Color(red: 0.024, green: 0.063, blue: 0.094)))

                // Oscilloscope Grid Lines
                var gridPath = Path()
                let colStep = max(24, size.width / 8.5)
                let rowStep = max(22, size.height / 5.5)
                var x: CGFloat = colStep
                while x < size.width {
                    gridPath.move(to: CGPoint(x: x, y: 0))
                    gridPath.addLine(to: CGPoint(x: x, y: size.height))
                    x += colStep
                }
                var y: CGFloat = rowStep
                while y < size.height {
                    gridPath.move(to: CGPoint(x: 0, y: y))
                    gridPath.addLine(to: CGPoint(x: size.width, y: y))
                    y += rowStep
                }
                context.stroke(
                    gridPath,
                    with: .color(Color(red: 0.275, green: 0.667, blue: 0.824).opacity(0.16)),
                    lineWidth: 1
                )

                // Bars are drawn while playing, which here means the grid
                // visualizer or a MilkDrop mode with no Butterchurn host.
                if isPlaying {
                    SpectrumBarStrip.draw(
                        in: &context,
                        size: size,
                        levels: graph.spectrumBars,
                        gradient: SpectrumBarStrip.gridGradient,
                        gap: 3,
                        heightRatio: 0.58,
                        floor: 0.08,
                        minimumHeight: 3
                    )
                }

                // 5 Animated Dashed Oscilloscope Curves (matching .scope-idle SVG in index.html & styles.css)
                let waveSamples = graph.waveformSamples
                let hasAudio = isPlaying && graph.hasActiveSignal
                let dashPhase = CGFloat(-t * 18.0)

                let curveConfigs: [(yRatio: CGFloat, amp: CGFloat, freq: Double, speed: Double, color: Color)] = [
                    (0.14, 0.08, 2.2, 1.1, Color(red: 0.494, green: 0.906, blue: 1.0)),  // #7ee7ff
                    (0.31, 0.00, 1.0, 0.8, Color(red: 0.494, green: 0.906, blue: 1.0)),  // #7ee7ff horizontal reference
                    (0.48, 0.11, 2.6, 1.3, Color(red: 0.843, green: 1.000, blue: 0.478)), // #d7ff7a
                    (0.68, 0.22, 3.2, 1.6, Color(red: 0.620, green: 0.796, blue: 1.0)),  // #9ecbff
                    (0.85, 0.09, 2.0, 0.9, Color(red: 0.353, green: 0.816, blue: 1.0))   // #5ad0ff
                ]

                for (idx, cfg) in curveConfigs.enumerated() {
                    var path = Path()
                    let steps = 96
                    for s in 0...steps {                        let normX = CGFloat(s) / CGFloat(steps)
                        let px = normX * size.width
                        let audioMod: CGFloat = {
                            guard hasAudio, !waveSamples.isEmpty else { return 0 }
                            let sampleIdx = min(waveSamples.count - 1, s * waveSamples.count / (steps + 1))
                            return CGFloat(waveSamples[sampleIdx]) * 0.16 * CGFloat(idx + 1) / 3.0
                        }()
                        let waveY: CGFloat
                        if cfg.amp == 0 && !hasAudio {
                            waveY = size.height * cfg.yRatio
                        } else {
                            let angle = Double(normX) * .pi * cfg.freq + t * cfg.speed + Double(idx) * 0.9
                            let secondary = cos(Double(normX) * .pi * (cfg.freq * 1.5) - t * 0.7) * 0.45
                            let offset = CGFloat(sin(angle) + secondary) * cfg.amp + audioMod
                            waveY = size.height * cfg.yRatio + offset * size.height
                        }
                        if s == 0 {
                            path.move(to: CGPoint(x: px, y: waveY))
                        } else {
                            path.addLine(to: CGPoint(x: px, y: waveY))
                        }
                    }

                    context.stroke(
                        path,
                        with: .color(cfg.color),
                        style: StrokeStyle(
                            lineWidth: 1.5,
                            lineCap: .round,
                            dash: [9, 6],
                            dashPhase: dashPhase * CGFloat(cfg.speed)
                        )
                    )
                }
            }
        }
    }

}

/// Rasterize a frequently redrawn view with Metal when a GPU is present.
private enum GPUCompositor {
    static let available = MTLCreateSystemDefaultDevice() != nil
}

extension View {
    @ViewBuilder
    func gpuComposited() -> some View {
        if GPUCompositor.available {
            drawingGroup(opaque: false)
        } else {
            self
        }
    }
}

