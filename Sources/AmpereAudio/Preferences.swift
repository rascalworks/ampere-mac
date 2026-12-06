import Foundation
import Observation

/// Persisted application preferences.
///
/// Persisted favourites, volume, panel state, and the selected visualizer.
/// The file lives at `~/Library/Application Support/Ampere/ampere-prefs.json`.
@MainActor
@Observable
public final class Preferences {
    public static let shared = Preferences()

    // MARK: - Window

    public var windowBounds: WindowBounds = WindowBounds() { didSet { scheduleSave() } }
    public var windowMaximized: Bool = false { didSet { scheduleSave() } }

    // MARK: - Radio

    public var radioVolume: Double = 0.85 { didSet { scheduleSave() } }
    public var lastStation: Station? { didSet { scheduleSave() } }
    public var userFavorites: [Station] = [] { didSet { scheduleSave() } }
    public var hiddenFavoriteIds: [String] = [] { didSet { scheduleSave() } }
    public var recentStations: [Station] = [] { didSet { scheduleSave() } }
    public var radioTab: String = "favorites" { didSet { scheduleSave() } }
    public var radioSource: String = "radio-browser" { didSet { scheduleSave() } }
    public var genresCollapsed: Bool = true { didSet { scheduleSave() } }
    public var lastCountry: String = "" { didSet { scheduleSave() } }

    // MARK: - Panels & view chrome

    public var equalizerOpen: Bool = true { didSet { scheduleSave() } }
    public var playlistOpen: Bool = true { didSet { scheduleSave() } }
    public var visualizerOpen: Bool = true { didSet { scheduleSave() } }
    public var visualizerMode: String = "milkdrop" { didSet { scheduleSave() } }
    public var visualizerPreset: String? { didSet { scheduleSave() } }
    public var radioPanelOpen: Bool = true { didSet { scheduleSave() } }
    public var libraryPanelOpen: Bool = false { didSet { scheduleSave() } }
    public var compactMode: Bool = false { didSet { scheduleSave() } }
    public var alwaysOnTop: Bool = false { didSet { scheduleSave() } }

    // MARK: - Library

    public var libraryFolder: String? { didSet { scheduleSave() } }
    public var librarySort: String = "name" { didSet { scheduleSave() } }

    // MARK: - Behaviour

    public var closeToTray: Bool = false { didSet { scheduleSave() } }
    public var hideFromDock: Bool = false { didSet { scheduleSave() } }
    public var menuBarSpectrum: Bool = true { didSet { scheduleSave() } }
    public var onboardingDismissed: Bool = false { didSet { scheduleSave() } }

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultFileURL()
        apply(Self.read(from: self.fileURL))
    }

    nonisolated public static func defaultFileURL() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Ampere", isDirectory: true)
            .appendingPathComponent("ampere-prefs.json", isDirectory: false)
    }

    // MARK: - Loading & saving

    private func apply(_ dto: PrefsData) {
        windowBounds = dto.windowBounds
        windowMaximized = dto.windowMaximized
        radioVolume = dto.radioVolume
        lastStation = dto.lastStation
        userFavorites = dto.userFavorites
        hiddenFavoriteIds = dto.hiddenFavoriteIds
        recentStations = dto.recentStations
        radioTab = dto.radioTab
        radioSource = dto.radioSource
        genresCollapsed = dto.genresCollapsed
        lastCountry = dto.lastCountry
        equalizerOpen = dto.equalizerOpen
        playlistOpen = dto.playlistOpen
        visualizerOpen = dto.visualizerOpen
        visualizerMode = dto.visualizerMode
        visualizerPreset = dto.visualizerPreset
        radioPanelOpen = dto.radioPanelOpen
        libraryPanelOpen = dto.libraryPanelOpen
        compactMode = dto.compactMode
        alwaysOnTop = dto.alwaysOnTop
        libraryFolder = dto.libraryFolder
        librarySort = dto.librarySort
        closeToTray = dto.closeToTray
        hideFromDock = dto.hideFromDock
        menuBarSpectrum = dto.menuBarSpectrum
        onboardingDismissed = dto.onboardingDismissed
    }

    private var snapshot: PrefsData {
        var dto = PrefsData()
        dto.windowBounds = windowBounds
        dto.windowMaximized = windowMaximized
        dto.radioVolume = radioVolume
        dto.lastStation = lastStation
        dto.userFavorites = userFavorites
        dto.hiddenFavoriteIds = hiddenFavoriteIds
        dto.recentStations = recentStations
        dto.radioTab = radioTab
        dto.radioSource = radioSource
        dto.genresCollapsed = genresCollapsed
        dto.lastCountry = lastCountry
        dto.equalizerOpen = equalizerOpen
        dto.playlistOpen = playlistOpen
        dto.visualizerOpen = visualizerOpen
        dto.visualizerMode = visualizerMode
        dto.visualizerPreset = visualizerPreset
        dto.radioPanelOpen = radioPanelOpen
        dto.libraryPanelOpen = libraryPanelOpen
        dto.compactMode = compactMode
        dto.alwaysOnTop = alwaysOnTop
        dto.libraryFolder = libraryFolder
        dto.librarySort = librarySort
        dto.closeToTray = closeToTray
        dto.hideFromDock = hideFromDock
        dto.menuBarSpectrum = menuBarSpectrum
        dto.onboardingDismissed = onboardingDismissed
        return dto
    }

    private static func read(from url: URL) -> PrefsData {
        guard let raw = try? Data(contentsOf: url), !raw.isEmpty else { return PrefsData() }
        return (try? JSONDecoder().decode(PrefsData.self, from: raw)) ?? PrefsData()
    }

    /// Coalesces bursts of edits into a single write.
    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    public func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(snapshot) else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

// MARK: - DTO

/// Window frame. Missing origin means the window has not been placed yet.
public struct WindowBounds: Codable, Sendable, Equatable {
    public var x: Int?
    public var y: Int?
    public var width: Int
    public var height: Int

    public init(x: Int? = nil, y: Int? = nil, width: Int = 800, height: Int = 740) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// On-disk shape. Decoding is tolerant: unknown keys are ignored, missing keys
/// fall back to the defaults below, and an unreadable station is dropped
/// instead of failing the whole file.
public struct PrefsData: Codable, Sendable {
    public var windowBounds: WindowBounds = .init()
    public var windowMaximized: Bool = false
    public var radioVolume: Double = 0.85
    public var lastStation: Station?
    public var userFavorites: [Station] = []
    public var hiddenFavoriteIds: [String] = []
    public var recentStations: [Station] = []
    public var radioTab: String = "favorites"
    public var radioSource: String = "radio-browser"
    public var genresCollapsed: Bool = true
    public var equalizerOpen: Bool = true
    public var playlistOpen: Bool = true
    public var visualizerOpen: Bool = true
    public var visualizerMode: String = "milkdrop"
    public var visualizerPreset: String?
    public var radioPanelOpen: Bool = true
    public var libraryPanelOpen: Bool = false
    public var closeToTray: Bool = false
    public var hideFromDock: Bool = false
    public var libraryFolder: String?
    public var librarySort: String = "name"
    public var alwaysOnTop: Bool = false
    public var menuBarSpectrum: Bool = true
    public var compactMode: Bool = false
    public var onboardingDismissed: Bool = false
    public var lastCountry: String = ""

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case windowBounds, windowMaximized, radioVolume, lastStation, userFavorites
        case hiddenFavoriteIds, recentStations, radioTab, radioSource, genresCollapsed
        case equalizerOpen, playlistOpen, visualizerOpen, visualizerMode, visualizerPreset
        case radioPanelOpen, libraryPanelOpen, closeToTray, hideFromDock, libraryFolder
        case librarySort, alwaysOnTop, menuBarSpectrum, compactMode, onboardingDismissed, lastCountry
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        windowBounds = try c.decodeIfPresent(WindowBounds.self, forKey: .windowBounds) ?? .init()
        windowMaximized = try c.decodeIfPresent(Bool.self, forKey: .windowMaximized) ?? false
        radioVolume = try c.decodeIfPresent(Double.self, forKey: .radioVolume) ?? 0.85
        lastStation = try c.decodeIfPresent(Station.self, forKey: .lastStation)
        userFavorites = Self.decodeStations(c, forKey: .userFavorites)
        hiddenFavoriteIds = try c.decodeIfPresent([String].self, forKey: .hiddenFavoriteIds) ?? []
        recentStations = Self.decodeStations(c, forKey: .recentStations)
        radioTab = try c.decodeIfPresent(String.self, forKey: .radioTab) ?? "favorites"
        radioSource = try c.decodeIfPresent(String.self, forKey: .radioSource) ?? "radio-browser"
        genresCollapsed = try c.decodeIfPresent(Bool.self, forKey: .genresCollapsed) ?? true
        equalizerOpen = try c.decodeIfPresent(Bool.self, forKey: .equalizerOpen) ?? true
        playlistOpen = try c.decodeIfPresent(Bool.self, forKey: .playlistOpen) ?? true
        visualizerOpen = try c.decodeIfPresent(Bool.self, forKey: .visualizerOpen) ?? true
        visualizerMode = try c.decodeIfPresent(String.self, forKey: .visualizerMode) ?? "milkdrop"
        visualizerPreset = try c.decodeIfPresent(String.self, forKey: .visualizerPreset)
        radioPanelOpen = try c.decodeIfPresent(Bool.self, forKey: .radioPanelOpen) ?? true
        libraryPanelOpen = try c.decodeIfPresent(Bool.self, forKey: .libraryPanelOpen) ?? false
        closeToTray = try c.decodeIfPresent(Bool.self, forKey: .closeToTray) ?? false
        hideFromDock = try c.decodeIfPresent(Bool.self, forKey: .hideFromDock) ?? false
        libraryFolder = try c.decodeIfPresent(String.self, forKey: .libraryFolder)
        librarySort = try c.decodeIfPresent(String.self, forKey: .librarySort) ?? "name"
        alwaysOnTop = try c.decodeIfPresent(Bool.self, forKey: .alwaysOnTop) ?? false
        menuBarSpectrum = try c.decodeIfPresent(Bool.self, forKey: .menuBarSpectrum) ?? true
        compactMode = try c.decodeIfPresent(Bool.self, forKey: .compactMode) ?? false
        onboardingDismissed = try c.decodeIfPresent(Bool.self, forKey: .onboardingDismissed) ?? false
        lastCountry = try c.decodeIfPresent(String.self, forKey: .lastCountry) ?? ""
    }

    private static func decodeStations(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) -> [Station] {
        let raw = (try? container.decodeIfPresent([Failable<Station>].self, forKey: key)) ?? nil
        return (raw ?? []).compactMap(\.value)
    }
}

/// Decodes `T` but yields `nil` instead of throwing, so one bad element cannot
/// take down a whole array.
private struct Failable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
