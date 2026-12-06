import AVFoundation
import Foundation
import UniformTypeIdentifiers

/// Represents a local audio track in the Ampere queue or library.
public struct Track: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public let url: URL
    public var title: String
    public var artist: String
    public var album: String?
    public var duration: TimeInterval

    public init(
        id: UUID = UUID(),
        url: URL,
        title: String? = nil,
        artist: String = "Local library",
        album: String? = nil,
        duration: TimeInterval = 0
    ) {
        self.id = id
        self.url = url
        self.title = title ?? url.deletingPathExtension().lastPathComponent
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    /// Supported local audio file extensions (matching `AVAudioFile` native support).
    public static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "aac", "wav", "flac", "aiff", "aif", "caf"
    ]

    public static func isSupported(url: URL) -> Bool {
        if supportedExtensions.contains(url.pathExtension.lowercased()) { return true }
        if AudioFileOpener.detectContainerExtension(for: url) != nil { return true }
        guard let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType else {
            return false
        }
        return type.conforms(to: .mp3)
            || type.conforms(to: .audio)
            || type.conforms(to: .mpeg4Audio)
            || type.conforms(to: .wav)
            || type.conforms(to: .aiff)
            || type.identifier == "public.mp3"
            || type.identifier == "public.aac-audio"
    }

    /// Loads ID3 / common metadata and exact duration asynchronously from a local file URL.
    public static func load(from url: URL) async -> Track {
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        var title = fallbackTitle
        var artist = "Local library"
        var album: String?
        var duration: TimeInterval = 0

        if let audioFile = try? AudioFileOpener.openForReading(url: url) {
            let sampleRate = audioFile.processingFormat.sampleRate
            if sampleRate > 0 {
                duration = Double(audioFile.length) / sampleRate
            }
        }

        let asset = AVURLAsset(url: url)
        if duration == 0 {
            if let cmDur = try? await asset.load(.duration), cmDur.isNumeric {
                let secs = CMTimeGetSeconds(cmDur)
                if secs.isFinite && secs > 0 {
                    duration = secs
                }
            }
        }
        if let metadata = try? await asset.load(.commonMetadata) {
            for item in metadata {
                guard let key = item.commonKey else { continue }
                switch key {
                case .commonKeyTitle:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        title = val
                    }
                case .commonKeyArtist:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        artist = val
                    }
                case .commonKeyAlbumName:
                    if let val = try? await item.load(.stringValue), !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        album = val
                    }
                default:
                    break
                }
            }
        }

        return Track(
            url: url,
            title: title,
            artist: artist,
            album: album,
            duration: duration
        )
    }
}
