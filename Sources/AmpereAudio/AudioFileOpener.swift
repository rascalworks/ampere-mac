import AVFoundation
import Foundation

/// Resolves and opens audio files for reading with `AVAudioFile`.
///
/// Handles audio files where the container format on disk does not match the file extension
/// (e.g. MPEG-4 / AAC / DASH streams saved with a `.mp3` extension, or FLAC / WAV misnamed as `.mp3`).
/// Core Audio's `AVAudioFile` parser relies strictly on the file extension; when a mismatch occurs,
/// `openForReading` inspects the magic bytes and transparently opens the file via an extension-matched
/// alias symlink.
public enum AudioFileOpener: Sendable {
    private static let lock = NSLock()
    private static let aliasDirectory: URL = {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ampere-aliases", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    /// Detects the true container extension from the header magic bytes.
    public static func detectContainerExtension(for url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 64)
        guard header.count >= 4 else { return nil }

        // 1. ISO MPEG-4 container (ftyp box at byte 4)
        if header.count >= 8,
           let box = String(data: header.subdata(in: 4..<8), encoding: .ascii),
           box == "ftyp" {
            return "m4a"
        }

        // 2. FLAC
        if let flac = String(data: header.subdata(in: 0..<4), encoding: .ascii), flac == "fLaC" {
            return "flac"
        }

        // 3. RIFF WAVE
        if header.count >= 12,
           let riff = String(data: header.subdata(in: 0..<4), encoding: .ascii), riff == "RIFF",
           let wave = String(data: header.subdata(in: 8..<12), encoding: .ascii), wave == "WAVE" {
            return "wav"
        }

        // 4. AIFF
        if header.count >= 12,
           let form = String(data: header.subdata(in: 0..<4), encoding: .ascii), form == "FORM",
           let aiff = String(data: header.subdata(in: 8..<12), encoding: .ascii), (aiff == "AIFF" || aiff == "AIFC") {
            return "aiff"
        }

        // 5. MP3 (ID3 tag or MPEG-1/2 Layer 3 sync word 0xFF 0xE0 mask)
        if header.count >= 3,
           let id3 = String(data: header.subdata(in: 0..<3), encoding: .ascii), id3 == "ID3" {
            return "mp3"
        }
        if header[0] == 0xFF && (header[1] & 0xE0) == 0xE0 {
            return "mp3"
        }

        // 6. CoreAudio CAF
        if let caf = String(data: header.subdata(in: 0..<4), encoding: .ascii), caf == "caff" {
            return "caf"
        }

        // 7. Ogg
        if let ogg = String(data: header.subdata(in: 0..<4), encoding: .ascii), ogg == "OggS" {
            return "ogg"
        }

        return nil
    }

    /// Resolves an alias symlink with the true extension if the file's current extension causes a mismatch.
    public static func resolvePlayableURL(for url: URL) -> URL {
        guard let detectedExt = detectContainerExtension(for: url) else { return url }
        let currentExt = url.pathExtension.lowercased()

        // If the detected extension is compatible with the current extension, no alias is needed
        if currentExt == detectedExt { return url }
        if (detectedExt == "m4a" && (currentExt == "mp4" || currentExt == "m4b" || currentExt == "aac")) ||
           (detectedExt == "aiff" && currentExt == "aif") {
            return url
        }

        lock.lock()
        defer { lock.unlock() }

        let baseName = url.deletingPathExtension().lastPathComponent
        let pathHash = String(format: "%08x", abs(url.path.hashValue))
        let aliasName = "\(baseName)-\(pathHash).\(detectedExt)"
        let aliasURL = aliasDirectory.appendingPathComponent(aliasName)

        // Ensure the symlink exists and points to the target url
        if FileManager.default.fileExists(atPath: aliasURL.path) {
            try? FileManager.default.removeItem(at: aliasURL)
        }
        try? FileManager.default.createSymbolicLink(at: aliasURL, withDestinationURL: url)
        SecurityScopedAccess.retain([url, aliasURL])
        return aliasURL
    }

    /// Opens `AVAudioFile` for reading, attempting container resolution if the primary open fails.
    public static func openForReading(url: URL) throws -> AVAudioFile {
        do {
            return try AVAudioFile(forReading: url)
        } catch let initialError {
            let aliasURL = resolvePlayableURL(for: url)
            if aliasURL != url {
                do {
                    return try AVAudioFile(forReading: aliasURL)
                } catch {
                    throw initialError
                }
            }
            throw initialError
        }
    }
}
