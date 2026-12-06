#if os(macOS)
import AmpereAudio
import AppKit

/// Menu-bar status item: an Ampere mark while idle that turns into a live
/// 16-band spectrum while audio is playing, with quick actions in its menu.
@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private static let barCount = 16
    private static let barWidth: CGFloat = 2.5
    private static let barGap: CGFloat = 1.0
    private static let barAreaWidth: CGFloat = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * barGap
    private static let barAreaHeight: CGFloat = 18
    private static let horizontalPadding: CGFloat = 4

    private let statusItem: NSStatusItem
    private let player: LocalPlayer
    private let radio: RadioController
    private let prefs: Preferences

    private var timer: Timer?
    private var analysisToken: UUID?
    private var spectrumView: MenuBarSpectrumView?
    private var lastTooltip = ""
    private var showingSpectrum = false

    init(player: LocalPlayer, radio: RadioController, prefs: Preferences) {
        self.player = player
        self.radio = radio
        self.prefs = prefs
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.image = Self.idleImage()
        statusItem.button?.toolTip = "Ampere"

        if let button = statusItem.button {
            let view = MenuBarSpectrumView(
                barCount: Self.barCount,
                barWidth: Self.barWidth,
                barGap: Self.barGap,
                barHeight: Self.barAreaHeight
            )
            view.isHidden = true
            view.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
            button.addSubview(view)
            self.spectrumView = view
        }

        // Drive the 16 CAGradientLayer bars straight from AudioGraph at 30 Hz
        // without calling `statusItem.button?.image = ...` (which triggers
        // AutoLayout, vImage color conversion, and replicant bitmap snapshots).
        analysisToken = player.graph.addAnalysisObserver(needsTimeDomain: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.showingSpectrum, let view = self.spectrumView else { return }
                view.update(levels: self.player.graph.spectrumBars)
            }
        }

        // Low-frequency timer only for tooltip text and idle/live transitions.
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - Live spectrum

    private func tick() {
        let name = nowPlayingText()
        if name != lastTooltip {
            lastTooltip = name
            statusItem.button?.toolTip = String(name.prefix(120))
        }

        let isLive = radio.isPlaying || player.state == .playing
        guard isLive, prefs.menuBarSpectrum else {
            showIdle()
            return
        }

        if !showingSpectrum {
            showingSpectrum = true
            statusItem.button?.image = nil
            statusItem.length = Self.barAreaWidth + Self.horizontalPadding * 2
            if let button = statusItem.button, let view = spectrumView {
                let y = max(0, ((button.bounds.height - Self.barAreaHeight) / 2).rounded())
                view.frame = CGRect(
                    x: Self.horizontalPadding,
                    y: y,
                    width: Self.barAreaWidth,
                    height: Self.barAreaHeight
                )
                view.isHidden = false
                view.update(levels: player.graph.spectrumBars)
            }
        }
    }

    private func showIdle() {
        guard showingSpectrum else { return }
        showingSpectrum = false
        spectrumView?.isHidden = true
        statusItem.length = NSStatusItem.variableLength
        statusItem.button?.image = Self.idleImage()
    }

    private func nowPlayingText() -> String {
        if radio.isPlaying, let station = radio.selectedStation {
            if let title = radio.streamTitle, !title.isEmpty {
                return "\(station.name) — \(title)"
            }
            return station.name
        }
        if let track = player.currentTrack {
            return "\(track.title) — \(track.artist)"
        }
        return "Ampere"
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild(menu)
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        let window = mainWindow
        let visible = window?.isVisible ?? false
        menu.addItem(actionItem(visible ? "Hide Ampere" : "Show Ampere", #selector(toggleWindow)))

        menu.addItem(.separator())
        let now = NSMenuItem(title: String(nowPlayingText().prefix(64)), action: nil, keyEquivalent: "")
        now.isEnabled = false
        menu.addItem(now)
        menu.addItem(.separator())

        menu.addItem(actionItem("Next station", #selector(nextStation)))
        menu.addItem(actionItem("I'm Feeling Lucky", #selector(feelingLucky)))
        menu.addItem(.separator())

        menu.addItem(checkItem("Always on Top", #selector(toggleAlwaysOnTop), prefs.alwaysOnTop))
        menu.addItem(checkItem("Menu bar spectrum", #selector(toggleMenuBarSpectrum), prefs.menuBarSpectrum))
        menu.addItem(checkItem("Close to tray", #selector(toggleCloseToTray), prefs.closeToTray))
        menu.addItem(checkItem("Hide from Dock", #selector(toggleHideFromDock), prefs.hideFromDock))
        menu.addItem(.separator())

        menu.addItem(actionItem("Quit Ampere", #selector(quit), key: "q"))
    }

    private func actionItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func checkItem(_ title: String, _ action: Selector, _ on: Bool) -> NSMenuItem {
        let item = actionItem(title, action)
        item.state = on ? .on : .off
        return item
    }

    private var mainWindow: NSWindow? {
        NSApplication.shared.windows.first { $0.canBecomeMain && $0.isVisible }
            ?? NSApplication.shared.windows.first { $0.canBecomeMain }
    }

    @objc private func toggleWindow() {
        if let window = mainWindow, window.isVisible {
            window.orderOut(nil)
            applyDockVisibility()
            return
        }
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
        } else {
            AmpereAppDelegate.shared?.reopenHandler?()
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        applyDockVisibility()
    }

    @objc private func nextStation() {
        if radio.isPlaying {
            radio.playNextStation()
        } else {
            player.nextTrack()
        }
    }

    @objc private func feelingLucky() {
        Task { await radio.feelingLucky() }
    }

    @objc private func toggleAlwaysOnTop() {
        prefs.alwaysOnTop.toggle()
    }

    @objc private func toggleMenuBarSpectrum() {
        prefs.menuBarSpectrum.toggle()
        if !prefs.menuBarSpectrum { showIdle() }
    }

    @objc private func toggleCloseToTray() {
        prefs.closeToTray.toggle()
    }

    @objc private func toggleHideFromDock() {
        prefs.hideFromDock.toggle()
        // Hiding the window is what takes the Dock icon away.
        if prefs.hideFromDock { mainWindow?.orderOut(nil) }
        applyDockVisibility()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    func applyDockVisibility() {
        AppActivation.applyDockVisibility()
    }

    // MARK: - Images

    /// The Ampere "A" mark, as a template image so it follows the menu-bar tint.
    private static func idleImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let scale = 18.0 / 36.0
            NSColor.black.setStroke()

            func line(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat, _ radius: CGFloat) {
                let path = NSBezierPath()
                path.move(to: NSPoint(x: x0 * scale, y: (36 - y0) * scale))
                path.line(to: NSPoint(x: x1 * scale, y: (36 - y1) * scale))
                path.lineWidth = radius * 2 * scale
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.stroke()
            }

            line(7, 30, 18, 6, 2.6)
            line(18, 6, 29, 30, 2.6)
            line(12, 20, 24, 20, 1.8)
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// GPU-composited 16-bar spectrum subview hosted inside `NSStatusBarButton`.
/// Passes all mouse events through (`hitTest` returns `nil`) so clicks still open
/// the status item menu normally.
@MainActor
private final class MenuBarSpectrumView: NSView {
    private let barCount: Int
    private let barWidth: CGFloat
    private let barGap: CGFloat
    private let maxBarHeight: CGFloat
    private var barLayers: [CAGradientLayer] = []

    init(barCount: Int, barWidth: CGFloat, barGap: CGFloat, barHeight: CGFloat) {
        self.barCount = barCount
        self.barWidth = barWidth
        self.barGap = barGap
        self.maxBarHeight = barHeight
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        let colors: [CGColor] = [
            CGColor(red: 0xe7 / 255, green: 0xff / 255, blue: 0x7a / 255, alpha: 1),
            CGColor(red: 0x3a / 255, green: 0xdf / 255, blue: 0xff / 255, alpha: 1),
            CGColor(red: 0x1d / 255, green: 0x6c / 255, blue: 0xff / 255, alpha: 1)
        ]
        let locations: [NSNumber] = [0.0, 0.45, 1.0]

        for i in 0..<barCount {
            let bar = CAGradientLayer()
            bar.colors = colors
            bar.locations = locations
            bar.startPoint = CGPoint(x: 0.5, y: 1.0)
            bar.endPoint = CGPoint(x: 0.5, y: 0.0)
            bar.actions = ["bounds": NSNull(), "position": NSNull(), "frame": NSNull()]
            bar.frame = CGRect(x: CGFloat(i) * (barWidth + barGap), y: 0, width: barWidth, height: 2)
            layer?.addSublayer(bar)
            barLayers.append(bar)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func update(levels source: [Float]) {
        let bars = SpectrumBarStrip.levels(source, count: barCount)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var i = 0
        while i < barCount {
            let level = max(CGFloat(0.08), min(CGFloat(1.0), CGFloat(bars[i])))
            let h = max(1.5, (level * (maxBarHeight - 1)).rounded(.toNearestOrAwayFromZero))
            barLayers[i].frame = CGRect(
                x: CGFloat(i) * (barWidth + barGap),
                y: 0,
                width: barWidth,
                height: h
            )
            i &+= 1
        }
        CATransaction.commit()
    }
}
#endif
