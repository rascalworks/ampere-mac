import Foundation

/// Represents an internet radio station in Ampere, matching `src/stations.js`,
/// `radio-catalogs.js`, and `radio-browser.js`.
public struct Station: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public var stationuuid: String?
    public var name: String
    public var network: String
    public var genre: String
    public var tags: [String]
    public var url: URL
    public var playlist: String?
    public var homepage: String?
    public var bitrate: Int
    public var codec: String
    public var country: String
    public var countrycode: String
    public var source: String

    public init(
        id: String,
        stationuuid: String? = nil,
        name: String,
        network: String = "Radio Browser",
        genre: String = "Stream",
        tags: [String] = [],
        url: URL,
        playlist: String? = nil,
        homepage: String? = nil,
        bitrate: Int = 0,
        codec: String = "MP3",
        country: String = "",
        countrycode: String = "",
        source: String = "favorite"
    ) {
        self.id = id
        self.stationuuid = stationuuid
        self.name = name
        self.network = network
        self.genre = genre
        self.tags = tags
        self.url = url
        self.playlist = playlist
        self.homepage = homepage
        self.bitrate = bitrate
        self.codec = codec
        self.country = country
        self.countrycode = countrycode
        self.source = source
    }

    /// Built-in starter favorites (empty by default so users only see stations they star).
    public static let defaultFavorites: [Station] = []
}

extension Station {
    private enum DecodingKeys: String, CodingKey {
        case id
        case stationuuid
        case name
        case network
        case genre
        case tags
        case url
        case playlist
        case homepage
        case bitrate
        case codec
        case country
        case countrycode
        case source
    }

    /// Tolerant decoder. Directory responses and saved prefs omit or vary a
    /// number of fields, so anything optional falls back to a default rather
    /// than failing the whole decode.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DecodingKeys.self)
        let urlString = try container.decodeIfPresent(String.self, forKey: .url) ?? ""
        guard let url = URL(string: urlString), !urlString.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .url,
                in: container,
                debugDescription: "Station is missing a usable url"
            )
        }
        let uuid = try container.decodeIfPresent(String.self, forKey: .stationuuid)
        self.init(
            id: try container.decodeIfPresent(String.self, forKey: .id) ?? uuid ?? urlString,
            stationuuid: uuid,
            name: try container.decodeIfPresent(String.self, forKey: .name) ?? urlString,
            network: try container.decodeIfPresent(String.self, forKey: .network) ?? "Radio Browser",
            genre: try container.decodeIfPresent(String.self, forKey: .genre) ?? "Stream",
            tags: try container.decodeIfPresent([String].self, forKey: .tags) ?? [],
            url: url,
            playlist: try container.decodeIfPresent(String.self, forKey: .playlist),
            homepage: try container.decodeIfPresent(String.self, forKey: .homepage),
            bitrate: try container.decodeIfPresent(Int.self, forKey: .bitrate) ?? 0,
            codec: try container.decodeIfPresent(String.self, forKey: .codec) ?? "MP3",
            country: try container.decodeIfPresent(String.self, forKey: .country) ?? "",
            countrycode: try container.decodeIfPresent(String.self, forKey: .countrycode) ?? "",
            source: try container.decodeIfPresent(String.self, forKey: .source) ?? "favorite"
        )
    }
}
