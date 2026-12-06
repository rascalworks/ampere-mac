import Foundation

/// Resolves public `.pls` and `.m3u` / `.m3u8` playlist links to their direct audio stream URL
/// and enforces the public HTTP(S) SSRF guard from `media-url.js` and `stream-playlist.js`.
public enum StreamPlaylistResolver {
    public static let userAgent = "Ampere/1.0 (macOS/iOS; personal radio player)"

    /// Returns `true` if the URL points to a `.pls`, `.m3u`, or `.m3u8` playlist.
    public static func looksLikePlaylist(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else { return false }
        let ext = url.pathExtension.lowercased()
        return ext == "pls" || ext == "m3u" || ext == "m3u8"
    }

    /// Returns `true` if the playlist text is an HTTP Live Streaming (HLS) manifest rather than a simple M3U list.
    public static func isHLSManifest(_ text: String) -> Bool {
        text.contains("#EXT-X-TARGETDURATION")
            || text.contains("#EXT-X-STREAM-INF")
            || text.contains("#EXT-X-MEDIA-SEQUENCE")
    }

    /// Port of `isPublicHttpUrl` from `media-url.js`: allows only public `http`/`https` hosts
    /// and blocks loopback, link-local, and RFC1918 private IP ranges.
    public static func isPublicHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        if url.user != nil || url.password != nil {
            return false
        }
        guard let rawHost = url.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased(),
              !rawHost.isEmpty
        else {
            return false
        }

        if rawHost == "localhost"
            || rawHost.hasSuffix(".localhost")
            || rawHost.hasSuffix(".local")
            || rawHost == "0.0.0.0"
            || rawHost == "::1" {
            return false
        }

        let octets = rawHost.split(separator: ".", omittingEmptySubsequences: false)
        if octets.count == 4, let a = Int(octets[0]), let b = Int(octets[1]),
           let c = Int(octets[2]), let d = Int(octets[3]),
           (0...255).contains(a), (0...255).contains(b), (0...255).contains(c), (0...255).contains(d) {
            if a == 0 || a == 10 || a == 127 { return false }
            if a == 169 && b == 254 { return false }
            if a == 192 && b == 168 { return false }
            if a == 172 && (16...31).contains(b) { return false }
        }

        if rawHost.hasPrefix("fe80:") || rawHost.hasPrefix("fc") || rawHost.hasPrefix("fd") {
            return false
        }

        return true
    }

    /// Extracts the first playable public HTTP(S) stream URL from `.pls` or `.m3u` text.
    public static func streamURL(fromPlaylistText text: String, fallback: URL? = nil) -> URL? {
        let lines = text.components(separatedBy: .newlines)

        // 1. Check PLS `File1=http...` lines
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.lowercased().hasPrefix("file") else { continue }
            guard let eqIndex = line.firstIndex(of: "=") else { continue }
            let prefix = line[..<eqIndex].trimmingCharacters(in: .whitespaces)
            let digits = prefix.dropFirst(4)
            guard digits.allSatisfy(\.isNumber) else { continue }
            let candidate = line[line.index(after: eqIndex)...].trimmingCharacters(in: .whitespaces)
            if let url = URL(string: candidate), isPublicHTTPURL(url) {
                return url
            }
        }

        // 2. Check M3U bare `http(s)://` lines
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            if let url = URL(string: line), isPublicHTTPURL(url) {
                return url
            }
        }

        if let fallback, isPublicHTTPURL(fallback), !looksLikePlaylist(fallback.absoluteString) {
            return fallback
        }
        return nil
    }

    /// Resolves a station's playlist or direct URL over the network (up to 2 levels deep).
    public static func resolveStreamURL(
        for station: Station,
        session: URLSession = .shared
    ) async throws -> URL {
        let candidateString: String
        if let playlist = station.playlist, !playlist.isEmpty {
            candidateString = playlist
        } else {
            candidateString = station.url.absoluteString
        }

        guard let candidateURL = URL(string: candidateString), isPublicHTTPURL(candidateURL) else {
            throw URLError(.badURL)
        }

        guard looksLikePlaylist(candidateURL.absoluteString) else {
            return candidateURL
        }

        let firstText = try await fetchText(from: candidateURL, session: session)
        guard let direct = streamURL(fromPlaylistText: firstText, fallback: station.url) else {
            throw URLError(.cannotParseResponse)
        }

        if looksLikePlaylist(direct.absoluteString) {
            let secondText = try await fetchText(from: direct, session: session)
            if let nested = streamURL(fromPlaylistText: secondText, fallback: direct) {
                return nested
            }
        }

        return direct
    }

    private static func fetchText(from url: URL, session: URLSession) async throws -> String {
        guard isPublicHTTPURL(url) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/pls+xml, audio/x-mpegurl, text/plain, */*", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        return String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }
}
