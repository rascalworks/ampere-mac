@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import Observation

/// Native MP3 / local audio file player built on `AVAudioEngine` and `AVAudioPlayerNode`.
///
/// Handles:
/// - Loading local audio files (`MP3`, `M4A`, `AAC`, `FLAC`, `WAV`, `AIFF`)
/// - Dynamic node format reconnection per file
/// - Sample-accurate current time tracking (`startFrame + playerTime.sampleTime`)
/// - Seeking via `scheduleSegment`
/// - Generation-guarded completion callbacks so `stop()` / `seek()` never trigger false track advances
/// - Hardware reconfiguration recovery (`AVAudioEngineConfigurationChange`)
/// - System `MPNowPlayingInfoCenter` and `MPRemoteCommandCenter` media key integration
@MainActor
@Observable
public final class LocalPlayer {
    public enum PlaybackState: String, Sendable, Equatable {
        case idle = "READY"
        case playing = "PLAYING"
        case paused = "PAUSED"
    }

    public private(set) var state: PlaybackState = .idle
    public private(set) var currentTrack: Track?
    public var queue: [Track] = []
    public private(set) var lastError: String?

    public var volume: Float = 0.85 {
        didSet {
            let clamped = min(1, max(0, volume))
            if volume != clamped { volume = clamped }
            graph.volume = clamped
        }
    }

    public var balance: Float = 0.0 {
        didSet {
            let clamped = min(1, max(-1, balance))
            if balance != clamped { balance = clamped }
            graph.balance = clamped
        }
    }

    @ObservationIgnored public let graph: AudioGraph
    @ObservationIgnored private var audioFile: AVAudioFile?
    @ObservationIgnored private var startFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var pausedFrame: AVAudioFramePosition = 0
    @ObservationIgnored private var generation: Int = 0
    @ObservationIgnored private var remoteCommandsConfigured = false

    public init(graph: AudioGraph = AudioGraph(), enableRemoteCommands: Bool = true) {
        self.graph = graph
        self.graph.volume = volume
        self.graph.addConfigurationChangeObserver { [weak self] in
            self?.handleEngineConfigurationChange()
        }
        if enableRemoteCommands {
            configureRemoteCommands()
        }
    }

    // MARK: - Queue & Loading

    /// Replaces the play queue with `tracks` and optionally starts playing the first track.
    public func setQueue(_ tracks: [Track], autoplay: Bool = true) {
        queue = tracks
        guard let first = tracks.first else {
            stop()
            return
        }
        try? load(first, autoplay: autoplay)
    }

    /// Appends tracks to the queue. If nothing is currently loaded, loads the first new track.
    public func appendTracks(_ tracks: [Track], autoplayIfIdle: Bool = false) {
        guard !tracks.isEmpty else { return }
        let wasIdle = currentTrack == nil
        queue.append(contentsOf: tracks)
        if wasIdle, let first = tracks.first {
            try? load(first, autoplay: autoplayIfIdle)
        }
    }

    /// Opens URLs asynchronously (extracting ID3 metadata and duration) and appends them to the queue.
    public func openURLs(_ urls: [URL], replaceQueue: Bool = false, autoplay: Bool = true) async {
        let validURLs = urls.filter(Track.isSupported(url:))
        guard !validURLs.isEmpty else { return }
        SecurityScopedAccess.retain(validURLs)

        var loaded: [Track] = []
        loaded.reserveCapacity(validURLs.count)
        for url in validURLs {
            // A file the player cannot open still has a name. Leaving it in the
            // queue shows a 0:00 row that never starts.
            guard (try? AudioFileOpener.openForReading(url: url)) != nil else {
                lastError = "Can't read \(url.lastPathComponent)"
                continue
            }
            let track = await Track.load(from: url)
            loaded.append(track)
        }
        guard !loaded.isEmpty else { return }

        if replaceQueue {
            setQueue(loaded, autoplay: autoplay)
        } else {
            let shouldPlay = autoplay && (state == .idle || currentTrack == nil)
            appendTracks(loaded, autoplayIfIdle: shouldPlay)
            if autoplay && !shouldPlay, let first = loaded.first {
                try? load(first, autoplay: true)
            }
        }
    }

    /// Loads a specific `Track` into the player node and schedules its audio frames.
    public func load(_ track: Track, autoplay: Bool = true) throws {
        lastError = nil
        generation &+= 1
        graph.filePlayer.stop()

        if !queue.contains(where: { $0.id == track.id }) {
            queue.append(track)
        }

        do {
            let readable = SecurityScopedAccess.persist(track.url)
            let file = try AudioFileOpener.openForReading(url: readable)
            graph.connectFilePlayer(format: file.processingFormat)
            self.audioFile = file
            self.currentTrack = track
            self.startFrame = 0
            self.pausedFrame = 0

            // The engine has to be running before the segment is scheduled.
            // Scheduling first and starting second plays silence.
            try graph.startIfNeeded()
            graph.connectFilePlayer(format: file.processingFormat)
            scheduleSegment(from: 0)

            if autoplay {
                graph.filePlayer.play()
                state = .playing
                updateNowPlayingInfo()
            } else {
                state = .paused
                updateNowPlayingInfo()
            }
        } catch {
            self.audioFile = nil
            self.state = .idle
            self.lastError = error.localizedDescription
            throw error
        }
    }

    // MARK: - Transport Controls

    public func play() throws {
        if audioFile == nil {
            if let currentTrack {
                try load(currentTrack, autoplay: true)
                return
            } else if let first = queue.first {
                try load(first, autoplay: true)
                return
            }
            return
        }

        try graph.startIfNeeded()

        // If stopped after reaching end or explicit stop(), reschedule from the start.
        // Do this after the engine is running, or the new segment is silent.
        if state == .idle {
            generation &+= 1
            graph.filePlayer.stop()
            startFrame = 0
            pausedFrame = 0
            if let file = audioFile {
                graph.connectFilePlayer(format: file.processingFormat)
            }
            scheduleSegment(from: 0)
        }

        graph.filePlayer.play()
        state = .playing
        updateNowPlayingInfo()
    }

    public func pause() {
        guard state == .playing else { return }
        pausedFrame = currentSampleFrame()
        graph.filePlayer.pause()
        state = .paused
        updateNowPlayingInfo()
    }

    public func togglePlayPause() {
        switch state {
        case .playing:
            pause()
        case .paused, .idle:
            try? play()
        }
    }

    public func stop() {
        generation &+= 1
        graph.filePlayer.stop()
        startFrame = 0
        pausedFrame = 0
        state = .idle
        updateNowPlayingInfo()
    }

    public func nextTrack() {
        guard !queue.isEmpty else { return }
        if let currentTrack, let idx = queue.firstIndex(where: { $0.id == currentTrack.id }) {
            let nextIdx = (idx + 1) % queue.count
            try? load(queue[nextIdx], autoplay: true)
        } else if let first = queue.first {
            try? load(first, autoplay: true)
        }
    }

    public func previousTrack() {
        guard !queue.isEmpty else { return }
        // Restart current track if more than 3 seconds have elapsed
        if currentTime > 3.0 {
            seek(to: 0)
            return
        }
        if let currentTrack, let idx = queue.firstIndex(where: { $0.id == currentTrack.id }) {
            let prevIdx = (idx - 1 + queue.count) % queue.count
            try? load(queue[prevIdx], autoplay: true)
        } else if let first = queue.first {
            try? load(first, autoplay: true)
        }
    }

    public func removeTrack(_ track: Track) {
        let wasCurrent = currentTrack?.id == track.id
        let wasPlaying = state == .playing
        queue.removeAll { $0.id == track.id }
        if wasCurrent {
            if let next = queue.first {
                try? load(next, autoplay: wasPlaying)
            } else {
                stop()
                currentTrack = nil
                audioFile = nil
            }
        }
    }

    // MARK: - Seeking & Timing

    /// Seeks to a position in seconds within the current file.
    public func seek(to seconds: TimeInterval) {
        guard let file = audioFile else { return }
        let wasPlaying = state == .playing
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return }

        let targetFrame = AVAudioFramePosition(seconds * sampleRate)
        let clampedFrame = min(max(0, targetFrame), max(0, file.length - 1))

        generation &+= 1
        graph.filePlayer.stop()

        startFrame = clampedFrame
        pausedFrame = clampedFrame
        scheduleSegment(from: clampedFrame)

        if wasPlaying {
            try? graph.startIfNeeded()
            graph.filePlayer.play()
            state = .playing
        } else if state == .idle {
            state = .paused
        }
        updateNowPlayingInfo()
    }

    /// Current playback time in seconds, calculated directly from the audio render timeline.
    public var currentTime: TimeInterval {
        guard let file = audioFile else { return 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        let frame = currentSampleFrame()
        return min(duration, max(0, Double(frame) / sampleRate))
    }

    /// Total duration of the loaded audio file in seconds.
    public var duration: TimeInterval {
        guard let file = audioFile else { return currentTrack?.duration ?? 0 }
        let sampleRate = file.processingFormat.sampleRate
        guard sampleRate > 0 else { return 0 }
        return Double(file.length) / sampleRate
    }

    private func currentSampleFrame() -> AVAudioFramePosition {
        guard let file = audioFile else { return 0 }
        if state == .paused {
            return pausedFrame
        }
        guard state == .playing,
              let nodeTime = graph.filePlayer.lastRenderTime,
              let playerTime = graph.filePlayer.playerTime(forNodeTime: nodeTime)
        else {
            return startFrame
        }
        return min(file.length, max(0, startFrame + playerTime.sampleTime))
    }

    // MARK: - Scheduling & Generation Guard

    private func scheduleSegment(from frame: AVAudioFramePosition) {
        guard let file = audioFile else { return }
        let remaining = AVAudioFrameCount(max(0, file.length - frame))
        guard remaining > 0 else { return }

        let scheduledGeneration = generation
        let handler = Self.makeSegmentCompletionHandler(for: self, generation: scheduledGeneration)
        graph.filePlayer.scheduleSegment(
            file,
            startingFrame: frame,
            frameCount: remaining,
            at: nil,
            completionCallbackType: .dataPlayedBack,
            completionHandler: handler
        )
    }

    private nonisolated static func makeSegmentCompletionHandler(
        for player: LocalPlayer,
        generation: Int
    ) -> @Sendable (AVAudioPlayerNodeCompletionCallbackType) -> Void {
        return { [weak player] _ in
            Task { @MainActor [weak player] in
                player?.handleSegmentFinished(forGeneration: generation)
            }
        }
    }

    private func handleSegmentFinished(forGeneration completedGeneration: Int) {
        // Ignore stale completions fired as a side effect of stop(), seek(), or load().
        guard completedGeneration == generation else { return }

        if let currentTrack,
           let idx = queue.firstIndex(where: { $0.id == currentTrack.id }),
           idx + 1 < queue.count {
            try? load(queue[idx + 1], autoplay: true)
        } else {
            startFrame = 0
            pausedFrame = 0
            state = .idle
            updateNowPlayingInfo()
        }
    }

    // MARK: - Hardware Configuration Recovery

    private func handleEngineConfigurationChange() {
        guard !graph.shouldIgnoreConfigurationRestart else { return }
        guard let file = audioFile else { return }
        let resumeFrame = pausedFrame > 0 ? pausedFrame : startFrame
        let wasPlaying = state == .playing

        generation &+= 1
        do {
            try graph.startIfNeeded()
        } catch {
            state = .paused
            lastError = error.localizedDescription
            return
        }
        graph.connectFilePlayer(format: file.processingFormat)
        startFrame = resumeFrame
        scheduleSegment(from: resumeFrame)

        if wasPlaying {
            graph.filePlayer.play()
            state = .playing
        }
    }

    // MARK: - System Media Keys & Now Playing

    private func configureRemoteCommands() {
        guard !remoteCommandsConfigured else { return }
        remoteCommandsConfigured = true

        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                try? self?.play()
                return .success
            }
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pause()
                return .success
            }
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.togglePlayPause()
                return .success
            }
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.nextTrack()
                return .success
            }
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.previousTrack()
                return .success
            }
        }
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let target = posEvent.positionTime
            MainActor.assumeIsolated {
                self?.seek(to: target)
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        let infoCenter = MPNowPlayingInfoCenter.default()
        guard let track = currentTrack else {
            infoCenter.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? 1.0 : 0.0
        ]
        if let album = track.album {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        infoCenter.nowPlayingInfo = info
    }
}
