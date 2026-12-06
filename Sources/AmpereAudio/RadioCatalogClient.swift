import Foundation

/// Native Radio Browser, SomaFM, and Radio Paradise directory client,
/// porting `radio-browser.js` and `radio-catalogs.js`.
public actor RadioCatalogClient {
    public enum Source: String, CaseIterable, Sendable {
        case radioBrowser = "radio-browser"
        case somaFM = "somafm"
        case radioParadise = "radio-paradise"

        public var label: String {
            switch self {
            case .radioBrowser: return "Radio Browser"
            case .somaFM: return "SomaFM"
            case .radioParadise: return "Radio Paradise"
            }
        }
        public var searchPlaceholder: String {
            switch self {
            case .radioBrowser: return "Search the world…"
            case .somaFM: return "Search SomaFM channels…"
            case .radioParadise: return "Search Radio Paradise…"
            }
        }
    }

    public struct CountryOption: Identifiable, Hashable, Sendable {
        public var id: String { code }
        public let code: String
        public let label: String
    }

    public static let countryOptions: [CountryOption] = [
        CountryOption(code: "", label: "Anywhere"),
        CountryOption(code: "US", label: "United States"),
        CountryOption(code: "GB", label: "United Kingdom"),
        CountryOption(code: "DE", label: "Germany"),
        CountryOption(code: "FR", label: "France"),
        CountryOption(code: "NL", label: "Netherlands"),
        CountryOption(code: "CA", label: "Canada"),
        CountryOption(code: "AU", label: "Australia"),
        CountryOption(code: "JP", label: "Japan"),
        CountryOption(code: "BR", label: "Brazil"),
        CountryOption(code: "ES", label: "Spain"),
        CountryOption(code: "IT", label: "Italy"),
        CountryOption(code: "SE", label: "Sweden"),
        CountryOption(code: "PL", label: "Poland"),
        CountryOption(code: "IN", label: "India")
    ]

    public static let defaultGenreChips: [String] = [
        "ambient", "chillout", "lofi", "downtempo", "synthwave",
        "electronic", "house", "deep house", "techno", "trance",
        "drum and bass", "dubstep", "disco", "jazz", "smooth jazz",
        "blues", "soul", "funk", "rnb", "hip hop",
        "rap", "pop", "80s", "90s", "70s",
        "rock", "classic rock", "indie", "alternative", "punk",
        "metal", "folk", "country", "acoustic", "classical",
        "soundtrack", "reggae", "dub", "latin", "world",
        "news", "talk"
    ]

    public func genreChips(for source: Source) async -> [String] {
        switch source {
        case .radioBrowser:
            return Self.defaultGenreChips
        case .somaFM:
            let stations = await fetchSomaFMStations()
            let tags = Set(stations.flatMap { $0.tags.map { $0.lowercased() } })
            return tags.sorted()
        case .radioParadise:
            let tags = Set(Self.radioParadiseStations.flatMap { $0.tags.map { $0.lowercased() } })
            return tags.sorted()
        }
    }

    private let session: URLSession
    /// `all.api.radio-browser.info` is the project's round-robin name and is the
    /// only host guaranteed to track their live mirrors; the numbered mirrors
    /// come and go (fi1/nl1/at1 no longer resolve), so they are fallbacks.
    private var mirrors: [String] = [
        "all.api.radio-browser.info",
        "de1.api.radio-browser.info",
        "de2.api.radio-browser.info"
    ]
    private var cachedSomaStations: [Station] = []
    private var somaCacheTime: Date = .distantPast

    public init(session: URLSession = .shared) {
        self.session = session
    }

    // MARK: - Unified Catalog Queries

    public func topStations(source: Source, limit: Int = 28, verifyStreams: Bool = true) async throws -> [Station] {
        switch source {
        case .radioParadise:
            return Self.radioParadiseStations
        case .somaFM:
            return Array((await fetchSomaFMStations()).prefix(limit))
        case .radioBrowser:
            let candidates = try await fetchRadioBrowser(
                path: "/json/stations/topvote/\(min(limit * 3, 100))",
                queryItems: [URLQueryItem(name: "hidebroken", value: "true")]
            )
            guard verifyStreams else { return Array(candidates.prefix(limit)) }
            let verified = await StreamProber.collectPlayable(from: candidates, want: limit)
            return verified.isEmpty ? Array(candidates.prefix(limit)) : verified
        }
    }

    public func searchStations(
        query: String = "",
        tag: String = "",
        countryCode: String = "",
        source: Source,
        limit: Int = 28,
        verifyStreams: Bool = true
    ) async throws -> [Station] {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountry = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        switch source {
        case .radioParadise:
            return Self.filterLocalCatalog(Self.radioParadiseStations, query: trimmedQuery, tag: trimmedTag)
        case .somaFM:
            let all = await fetchSomaFMStations()
            return Array(Self.filterLocalCatalog(all, query: trimmedQuery, tag: trimmedTag).prefix(limit))
        case .radioBrowser:
            var items: [URLQueryItem] = [
                URLQueryItem(name: "hidebroken", value: "true"),
                URLQueryItem(name: "order", value: "votes"),
                URLQueryItem(name: "reverse", value: "true"),
                URLQueryItem(name: "limit", value: String(min(limit * 3, 60)))
            ]
            if !trimmedQuery.isEmpty {
                items.append(URLQueryItem(name: "name", value: trimmedQuery))
            }
            if !trimmedTag.isEmpty {
                items.append(URLQueryItem(name: "tag", value: trimmedTag))
            }
            if !trimmedCountry.isEmpty {
                items.append(URLQueryItem(name: "countrycode", value: trimmedCountry))
            }
            var candidates = try await fetchRadioBrowser(path: "/json/stations/search", queryItems: items)
            if !trimmedTag.isEmpty {
                let promoted = candidates.compactMap { Self.promoteTag($0, wantedTag: trimmedTag) }
                if !promoted.isEmpty { candidates = promoted }
            }
            guard verifyStreams else { return Array(candidates.prefix(limit)) }
            let verified = await StreamProber.collectPlayable(from: candidates, want: limit)
            return verified.isEmpty ? Array(candidates.prefix(limit)) : verified
        }
    }

    /// Port of `luckyStation` + `firstThatPlay` from `radio-browser.js` and `src/renderer.js`:
    /// Fetches a random slice of stations for the given genre (or all genres if empty) and probes them
    /// concurrently to return up to `want` (default 6) verified live stations.
    public func luckyStations(
        tag: String = "",
        countryCode: String = "",
        excludeId: String? = nil,
        source: Source,
        want: Int = 6
    ) async throws -> [Station] {
        let trimmedTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCountry = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()

        switch source {
        case .radioParadise:
            let filtered = Self.filterLocalCatalog(Self.radioParadiseStations, query: "", tag: trimmedTag)
            let pool = filtered.isEmpty ? Self.radioParadiseStations : filtered
            return Array(pool.shuffled().prefix(want))
        case .somaFM:
            let all = await fetchSomaFMStations()
            let filtered = trimmedTag.isEmpty ? all : Self.filterLocalCatalog(all, query: "", tag: trimmedTag)
            var pool = filtered.isEmpty ? all : filtered
            if let excludeId {
                let others = pool.filter { $0.id != excludeId }
                if !others.isEmpty { pool = others }
            }
            return Array(pool.shuffled().prefix(want))
        case .radioBrowser:
            var items: [URLQueryItem] = [
                URLQueryItem(name: "hidebroken", value: "true"),
                URLQueryItem(name: "order", value: "random"),
                URLQueryItem(name: "limit", value: "40"),
                URLQueryItem(name: "offset", value: String(Int.random(in: 0..<80)))
            ]
            if !trimmedTag.isEmpty {
                items.append(URLQueryItem(name: "tag", value: trimmedTag))
            }
            if !trimmedCountry.isEmpty {
                items.append(URLQueryItem(name: "countrycode", value: trimmedCountry))
            }
            var candidates = (try? await fetchRadioBrowser(path: "/json/stations/search", queryItems: items)) ?? []
            if candidates.isEmpty {
                items.removeAll { $0.name == "offset" }
                candidates = (try? await fetchRadioBrowser(path: "/json/stations/search", queryItems: items)) ?? []
            }
            if !trimmedTag.isEmpty {
                let promoted = candidates.compactMap { Self.promoteTag($0, wantedTag: trimmedTag) }
                if !promoted.isEmpty { candidates = promoted }
            }
            if let excludeId {
                let others = candidates.filter { $0.id != excludeId && $0.stationuuid != excludeId }
                if !others.isEmpty { candidates = others }
            }
            if candidates.isEmpty && trimmedTag.isEmpty && trimmedCountry.isEmpty {
                candidates = (try? await topStations(source: .radioBrowser, limit: 40, verifyStreams: false)) ?? []
            }
            candidates.shuffle()
            let verified = await StreamProber.collectPlayable(from: Array(candidates.prefix(18)), want: want)
            return Array((verified.isEmpty ? candidates : verified).prefix(want))
        }
    }

    /// Port of `similarStations` from `radio-browser.js` and `radio-catalogs.js`.
    public func similarStations(to station: Station, source: Source, limit: Int = 20) async throws -> [Station] {
        switch source {
        case .radioParadise:
            return Self.radioParadiseStations.filter { $0.id != station.id }
        case .somaFM:
            let tagSet = Set(station.tags.map { $0.lowercased() })
            let all = await fetchSomaFMStations()
            return Array(
                all.filter { $0.id != station.id }
                    .sorted { a, b in
                        let aMatches = a.tags.filter { tagSet.contains($0.lowercased()) }.count
                        let bMatches = b.tags.filter { tagSet.contains($0.lowercased()) }.count
                        return aMatches > bMatches
                    }
                    .prefix(limit)
            )
        case .radioBrowser:
            let primaryTag = station.tags.first
                ?? station.genre.split(separator: "·").first.map { $0.trimmingCharacters(in: .whitespaces) }
                ?? ""
            if !primaryTag.isEmpty {
                let byTag = try await searchStations(query: "", tag: primaryTag, source: .radioBrowser, limit: limit + 4)
                return Array(byTag.filter { $0.id != station.id && $0.stationuuid != station.stationuuid }.prefix(limit))
            }
            return try await topStations(source: .radioBrowser, limit: limit)
        }
    }

    private static func promoteTag(_ station: Station, wantedTag: String) -> Station? {
        let want = wantedTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !want.isEmpty else { return station }
        guard let match = station.tags.first(where: { $0.lowercased() == want }) else {
            return nil
        }
        let rest = station.tags.filter { $0.lowercased() != want }
        let orderedTags = [match] + rest
        var copy = station
        copy.tags = orderedTags
        copy.genre = orderedTags.prefix(3).joined(separator: " · ")
        return copy
    }

    /// Registers a station click with Radio Browser and returns its latest `url_resolved` if available.
    public func registerClick(stationUUID: String) async -> URL? {
        guard !stationUUID.isEmpty else { return nil }
        struct ClickResponse: Decodable {
            let url_resolved: String?
            let url: String?
        }
        for host in mirrors.shuffled() {
            guard let url = URL(string: "https://\(host)/json/url/\(stationUUID)") else { continue }
            var req = URLRequest(url: url, timeoutInterval: 4)
            req.setValue(StreamPlaylistResolver.userAgent, forHTTPHeaderField: "User-Agent")
            if let (data, res) = try? await session.data(for: req),
               let http = res as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(ClickResponse.self, from: data) {
                let candidate = decoded.url_resolved ?? decoded.url ?? ""
                if let resolvedURL = URL(string: candidate), StreamPlaylistResolver.isPublicHTTPURL(resolvedURL) {
                    return resolvedURL
                }
            }
        }
        return nil
    }

    // MARK: - Radio Browser

    private struct RadioBrowserRow: Decodable {
        let stationuuid: String?
        let name: String?
        let url: String?
        let url_resolved: String?
        let homepage: String?
        let tags: String?
        let country: String?
        let countrycode: String?
        let codec: String?
        let bitrate: Int?
    }

    private func fetchRadioBrowser(path: String, queryItems: [URLQueryItem]) async throws -> [Station] {
        var lastError: Error = URLError(.cannotConnectToHost)
        for host in mirrors.shuffled() {
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = path
            components.queryItems = queryItems
            guard let url = components.url else { continue }

            var request = URLRequest(url: url, timeoutInterval: 6)
            request.setValue(StreamPlaylistResolver.userAgent, forHTTPHeaderField: "User-Agent")
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                    continue
                }
                let rows = try JSONDecoder().decode([RadioBrowserRow].self, from: data)
                return Self.filterPlayableRadioBrowserRows(rows)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private static func filterPlayableRadioBrowserRows(_ rows: [RadioBrowserRow]) -> [Station] {
        var stations: [Station] = []
        for row in rows {
            let rawURL = row.url_resolved ?? row.url ?? ""
            guard let streamURL = URL(string: rawURL),
                  StreamPlaylistResolver.isPublicHTTPURL(streamURL),
                  !StreamPlaylistResolver.looksLikePlaylist(rawURL)
            else { continue }

            let codec = (row.codec ?? "").uppercased()
            // Filter to natively decodable AudioFileStream codecs (MP3 & AAC)
            if !codec.isEmpty && !codec.contains("MP3") && !codec.contains("AAC") {
                continue
            }

            let tags = (row.tags ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            stations.append(
                Station(
                    id: row.stationuuid ?? rawURL,
                    stationuuid: row.stationuuid,
                    name: (row.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown station",
                    network: row.countrycode ?? row.country ?? "Radio Browser",
                    genre: tags.prefix(3).joined(separator: " · ").isEmpty ? (codec.isEmpty ? "Stream" : codec) : tags.prefix(3).joined(separator: " · "),
                    tags: tags,
                    url: streamURL,
                    homepage: row.homepage,
                    bitrate: row.bitrate ?? 0,
                    codec: codec.isEmpty ? "MP3" : codec,
                    country: row.country ?? "",
                    countrycode: row.countrycode ?? "",
                    source: Source.radioBrowser.rawValue
                )
            )
        }
        return stations
    }

    // MARK: - SomaFM & Radio Paradise

    private struct SomaCatalogResponse: Decodable {
        struct Channel: Decodable {
            struct PlaylistEntry: Decodable {
                let url: String?
                let format: String?
                let quality: String?
            }
            let id: String?
            let title: String?
            let genre: String?
            let playlists: [PlaylistEntry]?
        }
        let channels: [Channel]?
    }

    private func fetchSomaFMStations() async -> [Station] {
        if !cachedSomaStations.isEmpty && Date().timeIntervalSince(somaCacheTime) < 900 {
            return cachedSomaStations
        }
        guard let url = URL(string: "https://somafm.com/channels.json") else {
            return Self.somaFallbackStations
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue(StreamPlaylistResolver.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        if let (data, res) = try? await session.data(for: request),
           let http = res as? HTTPURLResponse, (200..<300).contains(http.statusCode),
           let catalog = try? JSONDecoder().decode(SomaCatalogResponse.self, from: data),
           let channels = catalog.channels {
            let mapped = channels.compactMap(Self.mapSomaChannel)
            if !mapped.isEmpty {
                cachedSomaStations = mapped
                somaCacheTime = Date()
                return mapped
            }
        }
        return Self.somaFallbackStations
    }

    private static func mapSomaChannel(_ ch: SomaCatalogResponse.Channel) -> Station? {
        guard let id = ch.id, let title = ch.title, let playlists = ch.playlists else { return nil }
        let chosen = playlists.first { $0.format == "mp3" && $0.quality == "highest" }
            ?? playlists.first { $0.format == "mp3" }
            ?? playlists.first { $0.url != nil }
        guard let playlistURLString = chosen?.url,
              let playlistURL = URL(string: playlistURLString),
              StreamPlaylistResolver.isPublicHTTPURL(playlistURL)
        else { return nil }

        let tags = (ch.genre ?? "")
            .split(whereSeparator: { $0 == "|" || $0 == "," })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }

        let mappedID: String
        switch id {
        case "groovesalad": mappedID = "fav-sf-groove"
        case "dronezone": mappedID = "fav-sf-drone"
        case "spacestation": mappedID = "fav-sf-space"
        default: mappedID = "somafm-\(id)"
        }

        return Station(
            id: mappedID,
            name: title,
            network: "SomaFM",
            genre: tags.isEmpty ? "Stream" : tags.joined(separator: " · "),
            tags: tags,
            url: playlistURL,
            playlist: playlistURLString,
            homepage: "https://somafm.com/\(id)/",
            bitrate: 128,
            codec: (chosen?.format ?? "MP3").uppercased(),
            source: Source.somaFM.rawValue
        )
    }

    private static func filterLocalCatalog(_ stations: [Station], query: String, tag: String) -> [Station] {
        let q = query.lowercased()
        let t = tag.lowercased()
        return stations.filter { station in
            let matchesQuery = q.isEmpty
                || station.name.lowercased().contains(q)
                || station.genre.lowercased().contains(q)
                || station.network.lowercased().contains(q)
            let matchesTag = t.isEmpty
                || station.tags.contains { $0.lowercased() == t }
                || station.genre.lowercased().contains(t)
            return matchesQuery && matchesTag
        }
    }

    public static let somaFallbackStations: [Station] = [
        Station(
            id: "somafm-groovesalad",
            name: "Groove Salad",
            network: "SomaFM",
            genre: "ambient · electronic",
            tags: ["ambient", "electronic"],
            url: URL(string: "https://ice6.somafm.com/groovesalad-128-mp3")!,
            homepage: "https://somafm.com/groovesalad/",
            bitrate: 128,
            codec: "MP3",
            source: Source.somaFM.rawValue
        ),
        Station(
            id: "somafm-dronezone",
            name: "Drone Zone",
            network: "SomaFM",
            genre: "ambient",
            tags: ["ambient"],
            url: URL(string: "https://ice6.somafm.com/dronezone-128-mp3")!,
            homepage: "https://somafm.com/dronezone/",
            bitrate: 128,
            codec: "MP3",
            source: Source.somaFM.rawValue
        ),
        Station(
            id: "somafm-spacestation",
            name: "Space Station Soma",
            network: "SomaFM",
            genre: "ambient · electronic",
            tags: ["ambient", "electronic"],
            url: URL(string: "https://ice6.somafm.com/spacestation-128-mp3")!,
            homepage: "https://somafm.com/spacestation/",
            bitrate: 128,
            codec: "MP3",
            source: Source.somaFM.rawValue
        )
    ]

    public static let radioParadiseStations: [Station] = [
        Station(
            id: "rp-main",
            name: "Main Mix",
            network: "Radio Paradise",
            genre: "Eclectic",
            tags: ["eclectic", "rock", "pop", "alternative"],
            url: URL(string: "https://stream.radioparadise.com/mp3-128")!,
            homepage: "https://radioparadise.com/",
            bitrate: 128,
            codec: "MP3",
            source: Source.radioParadise.rawValue
        ),
        Station(
            id: "rp-mellow",
            name: "Mellow Mix",
            network: "Radio Paradise",
            genre: "Mellow",
            tags: ["mellow", "ambient", "chillout"],
            url: URL(string: "https://stream.radioparadise.com/mellow-mp3")!,
            homepage: "https://radioparadise.com/",
            bitrate: 128,
            codec: "MP3",
            source: Source.radioParadise.rawValue
        )
    ]
}
