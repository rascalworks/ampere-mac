@preconcurrency import AVFoundation
import Foundation
import MediaPlayer
import Observation

/// Coordinates internet radio playback, directory browsing, favorites, retries, and
/// automatic network-interruption recovery, sharing the unified `AudioGraph`.
@MainActor
@Observable
public final class RadioController {
    public enum Status: Equatable, Sendable {
        case idle
        case info(String)
        case connecting(attempt: Int)
        case buffering
        case live
        case failed(String)

        public var displayText: String {
            switch self {
            case .idle: return "Idle"
            case .info(let text): return text
            case .connecting(let attempt): return attempt > 1 ? "Retry \(attempt)…" : "Connecting…"
            case .buffering: return "Buffering…"
            case .live: return "Live"
            case .failed(let message): return message
            }
        }

        public var isLive: Bool {
            if case .live = self { return true }
            return false
        }

        public var isError: Bool {
            if case .failed = self { return true }
            return false
        }

        /// Connecting, buffering, and live are the states where the queue meter is meaningful.
        public var showsBuffer: Bool {
            switch self {
            case .connecting, .buffering, .live: return true
            default: return false
            }
        }
    }

    public enum Tab: String, CaseIterable, Sendable {
        case favorites = "Favorites"
        case recent = "Recent"
        case browse = "Top / Search"
    }

    public static let maxPlayRetries = 3
    public static let maxRecentStations = 12

    public private(set) var status: Status = .idle
    /// Queued audio as a fraction of the pre-roll. 1 is full, 0 is empty.
    public private(set) var bufferFill: Double = 0
    /// Seconds of decoded audio still waiting to play.
    public private(set) var bufferSeconds: TimeInterval = 0
    /// The cushion the pipeline fills to before playing (the pre-roll), in seconds.
    public private(set) var bufferTarget: TimeInterval = 0
    public var selectedStation: Station? {
        didSet { preferences.lastStation = selectedStation }
    }
    public private(set) var streamTitle: String?
    public private(set) var skipOffered: Bool = false

    public var activeTab: Tab = .browse {
        didSet { preferences.radioTab = Self.persistKey(for: activeTab) }
    }
    public var activeSource: RadioCatalogClient.Source = .radioBrowser {
        didSet { preferences.radioSource = activeSource.rawValue }
    }
    public var activeCountry: String = "" {
        didSet { preferences.lastCountry = activeCountry }
    }
    public var searchQuery: String = ""
    public var activeGenre: String = ""
    public var genresCollapsed: Bool = true {
        didSet { preferences.genresCollapsed = genresCollapsed }
    }
    public private(set) var availableGenres: [String] = RadioCatalogClient.defaultGenreChips
    public private(set) var listLabel: String = "Top / Search results"

    public var volume: Float = 0.85 {
        didSet {
            let clamped = max(0, min(1, volume))
            graph.streamMixer.outputVolume = clamped
            // Round so a Float round-trip doesn't litter the JSON with 0.77999997.
            preferences.radioVolume = (Double(clamped) * 1000).rounded() / 1000
        }
    }

    public var favorites: [Station] = Station.defaultFavorites {
        didSet { preferences.userFavorites = favorites }
    }
    public var recentStations: [Station] = [] {
        didSet { preferences.recentStations = recentStations }
    }
    public var browseStations: [Station] = []
    public private(set) var isLoadingCatalog = false

    @ObservationIgnored public let preferences: Preferences
    @ObservationIgnored public let graph: AudioGraph
    @ObservationIgnored public let catalog: RadioCatalogClient
    @ObservationIgnored private let pipeline: StreamPipeline
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    @ObservationIgnored private var bufferMeterTask: Task<Void, Never>?
    @ObservationIgnored public weak var localPlayer: LocalPlayer?

    public init(
        graph: AudioGraph,
        localPlayer: LocalPlayer? = nil,
        catalog: RadioCatalogClient = RadioCatalogClient(),
        session: URLSession = URLSession(configuration: .ephemeral),
        preferences: Preferences = .shared
    ) {
        self.preferences = preferences
        self.graph = graph
        self.localPlayer = localPlayer
        self.catalog = catalog
        self.session = session
        let audioGraph = graph
        self.pipeline = StreamPipeline(ring: graph.streamRing, format: graph.streamFormat) { rate in
            await audioGraph.adoptStreamSampleRate(rate)
        } currentRenderRate: {
            await audioGraph.streamRenderRate
        }

        // Restore the persisted session (volume, favourites, tab, source, station).
        self.favorites = preferences.userFavorites
        self.recentStations = preferences.recentStations
        self.activeSource = RadioCatalogClient.Source(rawValue: preferences.radioSource) ?? .radioBrowser
        self.activeTab = Self.tab(fromPersistKey: preferences.radioTab)
        self.genresCollapsed = preferences.genresCollapsed
        self.activeCountry = preferences.lastCountry
        self.selectedStation = preferences.lastStation

        self.volume = Float(max(0, min(1, preferences.radioVolume)))
        self.graph.streamMixer.outputVolume = self.volume

        self.graph.addConfigurationChangeObserver { [weak self] in
            self?.handleEngineConfigurationChange()
        }
    }

    private static func persistKey(for tab: Tab) -> String {
        switch tab {
        case .favorites: return "favorites"
        case .recent: return "recent"
        case .browse: return "browse"
        }
    }

    private static func tab(fromPersistKey key: String) -> Tab {
        switch key {
        case "favorites": return .favorites
        case "recent": return .recent
        default: return .browse
        }
    }

    public var isPlaying: Bool {
        status == .live || status == .buffering
    }

    public var currentStationList: [Station] {
        switch activeTab {
        case .favorites: return favorites
        case .recent: return recentStations
        case .browse: return browseStations
        }
    }

    public func setTab(_ tab: Tab) {
        activeTab = tab
        switch tab {
        case .favorites: listLabel = "Favorites"
        case .recent: listLabel = "Recently played"
        case .browse: listLabel = "Top / Search results"
        }
    }

    public func setSource(_ next: RadioCatalogClient.Source) async {
        activeSource = next
        activeGenre = ""
        activeCountry = ""
        availableGenres = await catalog.genreChips(for: next)
        if activeTab == .browse {
            await loadTopStations()
        }
    }

    /// Port of `genreLabel(station)` from `src/renderer.js`.
    public func genreLabel(for station: Station) -> String {
        let want = activeGenre.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !want.isEmpty,
              let match = station.tags.first(where: { $0.lowercased() == want })
        else {
            return station.genre.isEmpty ? "Stream" : station.genre
        }
        let rest = station.tags.filter { $0.lowercased() != want }.prefix(2)
        return ([match] + rest).joined(separator: " · ")
    }

    // MARK: - Playback Lifecycle

    public func selectStation(_ station: Station) {
        selectedStation = station
        skipOffered = false
    }

    public func selectAndPlay(_ station: Station) {
        let wasSame = selectedStation?.id == station.id
        selectStation(station)
        if !wasSame || !isPlaying {
            playSelectedStation()
        }
    }

    public func playSelectedStation() {
        guard let station = selectedStation ?? currentStationList.first else { return }
        selectedStation = station
        skipOffered = false

        // Seamless handoff: pause local file player before radio takes the speakers
        localPlayer?.pause()

        pushRecent(station)
        streamTask?.cancel()
        streamTitle = nil

        streamTask = Task {
            await runStreamLoop(for: station)
        }
    }

    public func stop() {
        streamTask?.cancel()
        streamTask = nil
        stopBufferMeter()
        status = .idle
        streamTitle = nil
        skipOffered = false
        Task { await pipeline.stop() }
        updateNowPlayingInfo()
    }

    public func togglePlayStop() {
        if streamTask != nil && isPlaying {
            stop()
        } else {
            playSelectedStation()
        }
    }

    public func playNextStation() {
        let list = currentStationList
        guard !list.isEmpty else {
            skipOffered = false
            return
        }
        if let current = selectedStation, let idx = list.firstIndex(where: { $0.id == current.id }) {
            selectedStation = list[(idx + 1) % list.count]
        } else {
            selectedStation = list[0]
        }
        playSelectedStation()
    }

    public func playPreviousStation() {
        let list = currentStationList
        guard !list.isEmpty else { return }
        if let current = selectedStation, let idx = list.firstIndex(where: { $0.id == current.id }) {
            selectedStation = list[(idx - 1 + list.count) % list.count]
        } else {
            selectedStation = list[0]
        }
        playSelectedStation()
    }

    // MARK: - Favorites & Recents

    public func isFavorite(_ station: Station) -> Bool {
        favorites.contains { $0.id == station.id || $0.url == station.url }
    }

    public func toggleFavorite(_ station: Station) {
        if isFavorite(station) {
            favorites.removeAll { $0.id == station.id || $0.url == station.url }
            if !isPlaying { status = .info("Removed") }
        } else {
            favorites.append(station)
            if !isPlaying { status = .info("Saved ★") }
        }
    }

    private func pushRecent(_ station: Station) {
        recentStations.removeAll { $0.id == station.id }
        recentStations.insert(station, at: 0)
        if recentStations.count > Self.maxRecentStations {
            recentStations = Array(recentStations.prefix(Self.maxRecentStations))
        }
    }

    // MARK: - Directory Browsing, Genres & Lucky

    public func selectGenre(_ tag: String) {
        if activeGenre == tag {
            activeGenre = ""
        } else {
            activeGenre = tag
            genresCollapsed = true
        }
    }

    public func toggleGenresCollapsed() {
        genresCollapsed.toggle()
    }

    public func loadTopStations() async {
        isLoadingCatalog = true
        if !isPlaying { status = .info("Loading…") }
        defer { isLoadingCatalog = false }

        availableGenres = await catalog.genreChips(for: activeSource)
        if let stations = await topStationsWithRetry() {
            browseStations = stations
            activeGenre = ""
            // Background prefetch: keep the user's restored tab and just relabel
            // the browse list rather than yanking them onto it.
            listLabel = "Top / Search results"
            if !isPlaying { status = .idle }
        } else if !isPlaying, browseStations.isEmpty {
            // The directory rate-limits and blips; a failed fetch must not throw
            // away a list that is already on screen.
            status = .failed("API error")
        } else if !isPlaying {
            status = .idle
        }
    }

    /// The radio-browser directory answers slowly and occasionally resets the
    /// connection, so give the top list one quick second chance before the UI
    /// reports the directory as unreachable.
    private func topStationsWithRetry() async -> [Station]? {
        for attempt in 0..<2 {
            do {
                return try await catalog.topStations(source: activeSource, limit: 28)
            } catch {
                reportDirectoryError(error, attempt: attempt)
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(900)) }
            }
        }
        return nil
    }

    private func reportDirectoryError(_ error: Error, attempt: Int) {
        let text = "RADIO directory fetch failed (attempt \(attempt + 1)): \(error)\n"
        FileHandle.standardError.write(Data(text.utf8))
    }

    public func performSearch() async {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && activeGenre.isEmpty && activeCountry.isEmpty {
            await loadTopStations()
            return
        }

        isLoadingCatalog = true
        if !isPlaying { status = .info("Searching…") }
        defer { isLoadingCatalog = false }

        var results: [Station]?
        for attempt in 0..<2 {
            do {
                results = try await catalog.searchStations(
                    query: trimmed,
                    tag: activeGenre,
                    countryCode: activeCountry,
                    source: activeSource,
                    limit: 28
                )
                break
            } catch {
                reportDirectoryError(error, attempt: attempt)
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(900)) }
            }
        }

        guard let stations = results else {
            if !isPlaying { status = browseStations.isEmpty ? .failed("API error") : .idle }
            return
        }

        browseStations = stations
        activeTab = .browse
        if !trimmed.isEmpty {
            listLabel = "Results for “\(trimmed)”"
        } else if !activeGenre.isEmpty {
            listLabel = "Genre · \(activeGenre)"
        } else {
            listLabel = "Top / Search results"
        }
        if !isPlaying {
            status = stations.isEmpty ? .failed("No results") : .info("\(stations.count) found")
        }
    }

    /// Port of `feelingLucky()` and `showReadyStations(tag, label)` from `src/renderer.js`:
    /// Uses `activeGenre` if selected (or all genres if none selected), probes and loads up to 6
    /// verified playable stations into the Browse list, and does NOT auto-start playback.
    public func feelingLucky() async {
        let tag = activeGenre
        let label = tag.isEmpty ? "Feeling lucky" : "Genre · \(tag)"

        isLoadingCatalog = true
        if !isPlaying { status = .info("Finding stations…") }
        defer { isLoadingCatalog = false }

        do {
            let verified = try await catalog.luckyStations(
                tag: tag,
                countryCode: activeCountry,
                excludeId: selectedStation?.id,
                source: activeSource,
                want: 6
            )
            guard !verified.isEmpty else {
                if !isPlaying { status = .failed("No playable stations") }
                return
            }
            browseStations = Array(verified.prefix(6))
            activeTab = .browse
            listLabel = label
            if !isPlaying {
                status = .info("\(browseStations.count) ready — pick one")
            }
        } catch {
            if !isPlaying { status = .failed("API error") }
        }
    }

    /// Port of `findSimilar()` from `src/renderer.js`.
    public func findSimilar() async {
        guard let station = selectedStation else { return }
        isLoadingCatalog = true
        if !isPlaying { status = .info("Similar…") }
        defer { isLoadingCatalog = false }

        do {
            let stations = try await catalog.similarStations(to: station, source: activeSource, limit: 20)
            browseStations = stations
            activeTab = .browse
            listLabel = "Similar to \(station.name)"
            if !isPlaying {
                status = stations.isEmpty ? .failed("No results") : .info("\(stations.count) found")
            }
        } catch {
            if !isPlaying { status = .failed("API error") }
        }
    }

    // MARK: - Stream Loop, Retries & Network Interruption Recovery

    private func resolvePlayableURL(for station: Station) async -> URL {
        var resolved = (try? await StreamPlaylistResolver.resolveStreamURL(for: station, session: session))
            ?? station.url
        if let uuid = station.stationuuid,
           let clickURL = await catalog.registerClick(stationUUID: uuid) {
            if !StreamPlaylistResolver.looksLikePlaylist(clickURL.absoluteString) {
                resolved = clickURL
            }
        }
        return resolved
    }

    private func runStreamLoop(for station: Station) async {
        startBufferMeter()
        // A cancelled loop must not clear the meter. The next station has already
        // started its own poll by the time this defer runs.
        defer {
            if !Task.isCancelled {
                stopBufferMeter()
            }
        }

        do {
            try graph.startIfNeeded()
            graph.reconnectStreamPlayerIfNeeded()
        } catch {
            status = .failed("Audio engine failed")
            return
        }

        status = .connecting(attempt: 1)
        let streamURL = await resolvePlayableURL(for: station)
        guard !Task.isCancelled else { return }

        var attempt = 0
        while !Task.isCancelled {
            attempt += 1
            status = .connecting(attempt: attempt)
            var becameLiveAt: ContinuousClock.Instant?

            do {
                let events = await pipeline.run(url: streamURL, codecHint: station.codec, session: session)
                for try await event in events {
                    try Task.checkCancellation()
                    switch event {
                    case .buffering:
                        status = .buffering
                    case .live:
                        status = .live
                        becameLiveAt = .now
                        attempt = 0
                        updateNowPlayingInfo()
                    case .title(let title):
                        streamTitle = title
                        updateNowPlayingInfo()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }

                // If the stream played healthily for >10s before dropping, treat as a mid-stream
                // network interruption and reset retry count so we reconnect smoothly.
                if let liveStart = becameLiveAt, ContinuousClock.now - liveStart > .seconds(10) {
                    attempt = 0
                }

                if attempt >= Self.maxPlayRetries {
                    skipOffered = true
                    status = .failed("Failed — try next?")
                    await pipeline.stop()
                    return
                }

                await NetworkReachability.shared.waitUntilSatisfied()
                let backoffMs = 350 * max(1, attempt)
                try? await Task.sleep(for: .milliseconds(backoffMs))
            }
        }
    }

    private func startBufferMeter() {
        bufferMeterTask?.cancel()
        bufferMeterTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let level = await self.pipeline.bufferLevel()
                if Task.isCancelled { return }
                let roundedQueued = (level.queued * 10).rounded() / 10
                let fill = min(1, max(0, level.queued / level.capacity))
                if abs(self.bufferSeconds - roundedQueued) >= 0.05 {
                    self.bufferSeconds = roundedQueued
                }
                if self.bufferTarget != level.capacity {
                    self.bufferTarget = level.capacity
                }
                if abs(self.bufferFill - fill) >= 0.01 {
                    self.bufferFill = fill
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func stopBufferMeter() {
        bufferMeterTask?.cancel()
        bufferMeterTask = nil
        bufferSeconds = 0
        bufferFill = 0
    }

    private func handleEngineConfigurationChange() {
        guard !graph.shouldIgnoreConfigurationRestart else { return }
        guard isPlaying, let station = selectedStation else { return }
        streamTask?.cancel()
        streamTask = Task {
            await runStreamLoop(for: station)
        }
    }

    private func updateNowPlayingInfo() {
        guard isPlaying, let station = selectedStation else { return }
        let infoCenter = MPNowPlayingInfoCenter.default()
        infoCenter.nowPlayingInfo = [
            MPMediaItemPropertyTitle: streamTitle ?? station.name,
            MPMediaItemPropertyArtist: station.name,
            MPMediaItemPropertyAlbumTitle: "\(station.network) · \(station.genre)",
            MPNowPlayingInfoPropertyIsLiveStream: true,
            MPNowPlayingInfoPropertyPlaybackRate: status == .live ? 1.0 : 0.0
        ]
    }
}
