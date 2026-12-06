import Foundation

/// Reads and writes Ampere playlists as `ampere-playlist` v1 JSON under
/// Application Support.
public enum PlaylistStore {
    public static let format = "ampere-playlist"
    public static let version = 1

    /// `~/Library/Application Support/Ampere/playlists`
    public static var directory: URL {
        Preferences.defaultFileURL()
            .deletingLastPathComponent()
            .appendingPathComponent("playlists", isDirectory: true)
    }

    // MARK: - Document

    public struct Document: Codable, Sendable {
        public var format: String
        public var version: Int
        public var name: String
        public var savedAt: String?
        public var tracks: [Entry]
        public var radio: Station?

        public init(
            format: String = PlaylistStore.format,
            version: Int = PlaylistStore.version,
            name: String,
            savedAt: String? = nil,
            tracks: [Entry],
            radio: Station? = nil
        ) {
            self.format = format
            self.version = version
            self.name = name
            self.savedAt = savedAt
            self.tracks = tracks
            self.radio = radio
        }

        private enum CodingKeys: String, CodingKey {
            case format, version, name, savedAt, tracks, radio
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            format = try c.decodeIfPresent(String.self, forKey: .format) ?? PlaylistStore.format
            version = try c.decodeIfPresent(Int.self, forKey: .version) ?? PlaylistStore.version
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? "playlist"
            savedAt = try c.decodeIfPresent(String.self, forKey: .savedAt)
            let raw = (try? c.decodeIfPresent([Failable<Entry>].self, forKey: .tracks)) ?? nil
            tracks = (raw ?? []).compactMap(\.value)
            radio = try c.decodeIfPresent(Station.self, forKey: .radio)
        }
    }

    /// One playlist entry. `url` is the path or stream address. `fileUrl` is
    /// accepted on read for older playlist snapshots.
    public struct Entry: Codable, Sendable {
        public var url: String?
        public var fileUrl: String?
        public var defaultName: String?
        public var metaData: Metadata?

        public struct Metadata: Codable, Sendable {
            public var title: String?
            public var artist: String?
        }

        public init(track: Track) {
            self.url = track.url.absoluteString
            self.fileUrl = nil
            self.defaultName = track.title
            self.metaData = Metadata(title: track.title, artist: track.artist)
        }

        public init(url: String?, fileUrl: String? = nil, defaultName: String? = nil, metaData: Metadata? = nil) {
            self.url = url
            self.fileUrl = fileUrl
            self.defaultName = defaultName
            self.metaData = metaData
        }

        /// Resolves the entry back into a playable `Track`, or `nil` when there
        /// is no usable URL.
        public var track: Track? {
            guard let resolved = Self.resolveURL(url ?? fileUrl) else { return nil }
            let title = defaultName ?? metaData?.title ?? resolved.deletingPathExtension().lastPathComponent
            return Track(
                url: resolved,
                title: title,
                artist: metaData?.artist ?? "Local library"
            )
        }

        private static func resolveURL(_ raw: String?) -> URL? {
            guard let raw, !raw.isEmpty else { return nil }
            if let url = URL(string: raw), url.scheme != nil {
                return url
            }
            // Bare paths (with spaces etc.) fall back to a file URL.
            return URL(fileURLWithPath: raw)
        }
    }

    public struct SavedFile: Identifiable, Sendable {
        public var id: URL { url }
        public var url: URL
        public var name: String
        public var modified: Date
    }

    // MARK: - Save & load

    /// Writes to an explicit location (e.g. from a save panel).
    @discardableResult
    public static func save(
        tracks: [Track],
        radio: Station?,
        to url: URL,
        name: String? = nil
    ) throws -> URL {
        let document = Document(
            name: name ?? url.deletingPathExtension().lastPathComponent,
            savedAt: ISO8601DateFormatter().string(from: Date()),
            tracks: tracks.map(Entry.init(track:)),
            radio: radio
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes, .sortedKeys]
        try encoder.encode(document).write(to: url, options: .atomic)
        return url
    }

    /// Writes into the playlists directory as `<safe-name>-<timestamp>.json`.
    @discardableResult
    public static func save(
        tracks: [Track],
        radio: Station?,
        suggestedName: String?
    ) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safe = sanitize(suggestedName ?? "playlist")
        let stamp = ISO8601DateFormatter()
            .string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
            .prefix(19)
        let url = directory.appendingPathComponent("\(safe)-\(stamp).json")
        return try save(tracks: tracks, radio: radio, to: url, name: safe)
    }

    public static func load(from url: URL) throws -> Document {
        try JSONDecoder().decode(Document.self, from: Data(contentsOf: url))
    }

    public static func savedPlaylists() -> [SavedFile] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return entries
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { url in
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))
                    .flatMap(\.contentModificationDate) ?? .distantPast
                return SavedFile(url: url, name: url.lastPathComponent, modified: modified)
            }
            .sorted { $0.modified > $1.modified }
    }

    /// Strips characters outside letters, digits, `_`, `.`, `-`, and space so a
    /// generated file name is portable.
    static func sanitize(_ name: String) -> String {
        let kept = name.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar)
                || scalar == "_" || scalar == "." || scalar == "-" || scalar == " "
        }
        let cleaned = String(kept.map { Character($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = String(cleaned.prefix(80))
        return clipped.isEmpty ? "playlist" : clipped
    }
}

/// Decodes `T` but yields `nil` instead of throwing, so one bad array element
/// cannot discard the whole playlist.
private struct Failable<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}
