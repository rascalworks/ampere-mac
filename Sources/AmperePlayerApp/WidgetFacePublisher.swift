#if os(macOS)
import AmpereAudio
import AppKit
import WidgetKit

/// Publishes the player face for the 1×1 desktop widget and runs the controls
/// the widget posts. Spectrum frames are the same bars the deck meter uses.
@MainActor
final class WidgetFacePublisher {
    private let player: LocalPlayer
    private let radio: RadioController
    /// Held for the life of the app. The run loop keeps it scheduled; the
    /// publisher is never torn down before exit.
    nonisolated(unsafe) private var timer: Timer?
    private var commandObserver: NSObjectProtocol?
    private var lastKey: Data?
    private var lastSave = Date.distantPast
    private var lastBroadcast = Date.distantPast
    private var lastCommand: (WidgetTransport, Date)?
    private static let idleBars = Array(repeating: Float(0.06), count: WidgetFaceStore.barCount)
    /// Keeps `WidgetFace.showsPlaying` (< 10s staleness window) alive without
    /// hammering disk or `distnoted` on every frame.
    private static let playingHeartbeatInterval: TimeInterval = 4.0
    private let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    init(player: LocalPlayer, radio: RadioController) {
        self.player = player
        self.radio = radio

        // Widget commands arrive immediately via Darwin & Distributed notifications;
        // this 1 Hz timer is only for file-queue fallback and playing heartbeats.
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        listenForCommands()
        tick()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.publishStopped() }
        }
    }

    private func listenForCommands() {
        commandObserver = DistributedNotificationCenter.default().addObserver(
            forName: WidgetFaceStore.commandNote,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let command = WidgetFaceStore.command(from: note)
            MainActor.assumeIsolated {
                guard let command else { return }
                self?.accept(command)
            }
        }

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        for action in WidgetTransport.allCases {
            CFNotificationCenterAddObserver(
                center,
                observer,
                darwinCommandCallback,
                WidgetFaceStore.darwinCommandName(action) as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    fileprivate func accept(_ action: WidgetTransport) {
        if let lastCommand, lastCommand.0 == action, Date().timeIntervalSince(lastCommand.1) < 0.3 {
            return
        }
        lastCommand = (action, Date())
        perform(action)
        // The widget reads this note; don't wait for the next timer tick.
        let face = makeFace()
        publish(face, force: true)
        WidgetFaceStore.broadcast(stamped(face))
        lastBroadcast = Date()
    }

    private func tick() {
        while let action = WidgetFaceStore.takeCommand() {
            accept(action)
        }
        let face = makeFace()
        publish(face, force: false)
    }

    private func stamped(_ face: WidgetFace) -> WidgetFace {
        var stamped = face
        stamped.updatedAt = Date()
        return stamped
    }

    private func publishStopped() {
        var face = makeFace()
        face.isPlaying = false
        face.bars = Self.idleBars
        publish(face, force: true)
    }

    private func publish(_ face: WidgetFace, force: Bool) {
        var comparable = face
        comparable.updatedAt = .distantPast
        comparable.bars = []
        let key = (try? encoder.encode(comparable)) ?? Data()
        let changed = key != lastKey
        let now = Date()
        let needsHeartbeat = face.isPlaying && now.timeIntervalSince(lastSave) >= Self.playingHeartbeatInterval
        guard force || changed || needsHeartbeat else { return }

        var stamped = face
        stamped.updatedAt = now
        WidgetFaceStore.save(stamped)
        lastSave = now

        if changed || force || now.timeIntervalSince(lastBroadcast) >= Self.playingHeartbeatInterval {
            WidgetFaceStore.broadcast(stamped)
            lastBroadcast = now
        }
        if changed || force {
            lastKey = key
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetFaceStore.widgetKind)
        }
    }

    private func makeFace() -> WidgetFace {
        let playingRadio = radio.isPlaying
        let playingFile = player.state == .playing

        if playingRadio || (radio.selectedStation != nil && player.currentTrack == nil) {
            let station = radio.selectedStation
            let trimmed = radio.streamTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let subtitle = trimmed.isEmpty ? (station?.network ?? "Internet radio") : trimmed
            return WidgetFace(
                modeLabel: playingRadio ? "Live" : "Ready",
                title: station?.name ?? "Online Radio",
                subtitle: subtitle,
                statusLeft: playingRadio ? "Live" : "—",
                statusRight: playingRadio ? "Stream" : "—",
                isPlaying: playingRadio,
                volume: Double(player.volume),
                bars: Self.idleBars,
                updatedAt: .distantPast
            )
        }

        if let track = player.currentTrack {
            let elapsed = player.currentTime
            let total = player.duration
            return WidgetFace(
                modeLabel: "File",
                title: track.title,
                subtitle: player.lastError ?? track.artist,
                statusLeft: Self.formatTime(elapsed),
                statusRight: total > 0 ? Self.formatTime(total) : "—",
                isPlaying: playingFile,
                volume: Double(player.volume),
                bars: Self.idleBars,
                updatedAt: .distantPast
            )
        }

        return WidgetFace(
            modeLabel: "Ready",
            title: "Nothing queued",
            subtitle: "Open Ampere to play",
            statusLeft: "—",
            statusRight: "—",
            isPlaying: false,
            volume: Double(player.volume),
            bars: Self.idleBars,
            updatedAt: .distantPast
        )
    }

    private func perform(_ action: WidgetTransport) {
        switch action {
        case .previous:
            if radio.isPlaying || (radio.selectedStation != nil && player.state != .playing) {
                radio.playPreviousStation()
            } else {
                player.previousTrack()
            }
        case .toggle:
            if radio.isPlaying {
                radio.stop()
            } else if player.queue.isEmpty, radio.selectedStation != nil {
                radio.playSelectedStation()
            } else if player.queue.isEmpty {
                NotificationCenter.default.post(name: .openAudioFilesRequested, object: nil)
                NSApplication.shared.activate(ignoringOtherApps: true)
            } else {
                player.togglePlayPause()
            }
        case .stop:
            radio.stop()
            player.stop()
        case .next:
            if radio.isPlaying {
                radio.playNextStation()
            } else {
                player.nextTrack()
            }
        case .volumeDown:
            setVolume(player.volume - 0.05)
        case .volumeUp:
            setVolume(player.volume + 0.05)
        }
    }

    private func setVolume(_ value: Float) {
        let clamped = min(1, max(0, value))
        player.volume = clamped
        radio.volume = clamped
    }

    private static func formatTime(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Darwin notifications have no payload, so the action is the last path component
/// of the name. A C callback is required; it hops back onto the main actor.
private let darwinCommandCallback: CFNotificationCallback = { _, observer, name, _, _ in
    guard let observer, let name else { return }
    let raw = String(name.rawValue).split(separator: ".").last.map(String.init) ?? ""
    let publisher = Unmanaged<WidgetFacePublisher>.fromOpaque(observer).takeUnretainedValue()
    Task { @MainActor in
        guard let command = WidgetTransport(rawValue: raw) else { return }
        publisher.accept(command)
    }
}
#endif
