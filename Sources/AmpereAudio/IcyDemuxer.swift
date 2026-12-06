import Foundation

/// Demultiplexes Shoutcast / Icecast `icy-metaint` metadata blocks from an audio byte stream.
///
/// Metadata blocks are stripped from the audio payload so the decoder does not
/// choke after the first `metaint` bytes. `StreamTitle='...';` is parsed so the
/// player can display live song and artist changes.
public struct IcyDemuxer: Sendable {
    public let metaint: Int
    private var audioLeft: Int
    private var metaLeft: Int = 0
    private var metaBuffer = Data()

    public init(metaint: Int) {
        self.metaint = max(0, metaint)
        self.audioLeft = self.metaint
    }

    /// Feeds a raw network chunk and returns the pure audio bytes, invoking `onTitle` whenever
    /// a non-empty `StreamTitle` is decoded from an ICY metadata block.
    public mutating func feed(_ chunk: Data, onTitle: (String) -> Void = { _ in }) -> Data {
        guard metaint > 0, !chunk.isEmpty else { return chunk }

        var audioOut = Data()
        audioOut.reserveCapacity(chunk.count)

        var index = chunk.startIndex
        let end = chunk.endIndex

        while index < end {
            if metaLeft > 0 {
                let take = min(metaLeft, end - index)
                metaBuffer.append(chunk[index ..< index + take])
                metaLeft -= take
                index += take

                if metaLeft == 0 {
                    if let title = Self.extractStreamTitle(from: metaBuffer) {
                        onTitle(title)
                    }
                    metaBuffer.removeAll(keepingCapacity: true)
                }
            } else if audioLeft == 0 {
                let lengthByte = Int(chunk[index])
                metaLeft = lengthByte * 16
                index += 1
                audioLeft = metaint
            } else {
                let take = min(audioLeft, end - index)
                audioOut.append(chunk[index ..< index + take])
                audioLeft -= take
                index += take
            }
        }

        return audioOut
    }

    /// Parses `StreamTitle='Artist - Song';` from raw ICY metadata bytes.
    /// Falls back to ISO-Latin-1 when stations send non-UTF-8 characters.
    public static func extractStreamTitle(from data: Data) -> String? {
        let trimmed = data.prefix { $0 != 0 }
        guard !trimmed.isEmpty else { return nil }

        let text = String(data: trimmed, encoding: .utf8)
            ?? String(data: trimmed, encoding: .isoLatin1)
            ?? ""

        guard let markerRange = text.range(of: "StreamTitle='") else { return nil }
        let afterMarker = text[markerRange.upperBound...]
        let titleSlice: Substring
        if let endRange = afterMarker.range(of: "';") {
            titleSlice = afterMarker[..<endRange.lowerBound]
        } else if let quoteIndex = afterMarker.firstIndex(of: "'") {
            titleSlice = afterMarker[..<quoteIndex]
        } else {
            titleSlice = afterMarker
        }

        let cleaned = titleSlice.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? nil : cleaned
    }
}
