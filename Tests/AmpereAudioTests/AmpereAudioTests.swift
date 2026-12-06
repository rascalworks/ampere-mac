import AudioToolbox
@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AmpereAudio

@Suite("AmpereAudio MP3 & Internet Radio Tests")
struct AmpereAudioTests {
    /// Generates a temporary stereo sine-wave audio file for deterministic unit testing.
    private static func makeSineWaveFile(
        durationSeconds: Double = 1.5,
        sampleRate: Double = 44_100
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-test-\(UUID().uuidString).wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let frameCount = AVAudioFrameCount(durationSeconds * sampleRate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)!
        buffer.frameLength = frameCount

        if let channels = buffer.floatChannelData {
            for frame in 0..<Int(frameCount) {
                let sample = sin(Float(frame) * 2 * .pi * 440.0 / Float(sampleRate)) * 0.25
                channels[0][frame] = sample
                channels[1][frame] = sample
            }
        }

        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }

    @Test("Track metadata & duration loading")
    func trackLoadsDuration() async throws {
        let url = try Self.makeSineWaveFile(durationSeconds: 2.0, sampleRate: 44_100)
        defer { try? FileManager.default.removeItem(at: url) }

        let track = await Track.load(from: url)
        #expect(abs(track.duration - 2.0) < 0.05)
        #expect(Track.isSupported(url: url))
    }

    @Test("LocalPlayer load, seek, and queue transitions without spurious skip")
    @MainActor
    func localPlayerSeekAndQueue() async throws {
        let url1 = try Self.makeSineWaveFile(durationSeconds: 2.0, sampleRate: 44_100)
        let url2 = try Self.makeSineWaveFile(durationSeconds: 1.0, sampleRate: 48_000)
        defer {
            try? FileManager.default.removeItem(at: url1)
            try? FileManager.default.removeItem(at: url2)
        }

        let track1 = await Track.load(from: url1)
        let track2 = await Track.load(from: url2)

        let player = LocalPlayer(enableRemoteCommands: false)
        player.setQueue([track1, track2], autoplay: false)

        #expect(player.currentTrack?.id == track1.id)
        #expect(player.state == .paused)
        #expect(abs(player.duration - 2.0) < 0.05)

        // Seeking while paused should update currentTime and NOT advance to track2
        player.seek(to: 1.25)
        try await Task.sleep(for: .milliseconds(50))
        #expect(player.currentTrack?.id == track1.id)
        #expect(abs(player.currentTime - 1.25) < 0.05)

        // Switching to a 48 kHz track should dynamically reconnect the player node format
        player.nextTrack()
        #expect(player.currentTrack?.id == track2.id)
        #expect(player.graph.filePlayer.outputFormat(forBus: 0).sampleRate == 48_000)

        player.stop()
        #expect(player.state == .idle)
    }

    @Test("AudioFileOpener detects container extensions from magic bytes")
    func audioFileOpenerDetectsContainers() throws {
        let tmp = FileManager.default.temporaryDirectory

        let m4aURL = tmp.appendingPathComponent("test-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: m4aURL) }
        var m4aData = Data([0x00, 0x00, 0x00, 0x20])
        m4aData.append(contentsOf: "ftypM4A ".utf8)
        try m4aData.write(to: m4aURL)
        #expect(AudioFileOpener.detectContainerExtension(for: m4aURL) == "m4a")

        let flacURL = tmp.appendingPathComponent("test-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: flacURL) }
        try Data("fLaC1234".utf8).write(to: flacURL)
        #expect(AudioFileOpener.detectContainerExtension(for: flacURL) == "flac")

        let wavURL = tmp.appendingPathComponent("test-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: wavURL) }
        var wavData = Data("RIFF".utf8)
        wavData.append(contentsOf: [0x00, 0x00, 0x00, 0x00])
        wavData.append(contentsOf: "WAVE".utf8)
        try wavData.write(to: wavURL)
        #expect(AudioFileOpener.detectContainerExtension(for: wavURL) == "wav")

        let mp3URL = tmp.appendingPathComponent("test-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: mp3URL) }
        try Data("ID3\u{03}\u{00}".utf8).write(to: mp3URL)
        #expect(AudioFileOpener.detectContainerExtension(for: mp3URL) == "mp3")
    }

    @Test("AudioFileOpener resolves mismatched mp3 container to playable audio file")
    func audioFileOpenerResolvesMismatchedFile() async throws {
        let sampleRate = 44_100.0
        let wavURL = try Self.makeSineWaveFile(durationSeconds: 1.0, sampleRate: sampleRate)
        defer { try? FileManager.default.removeItem(at: wavURL) }

        // Copy WAV file to an .mp3 filename (container mismatch)
        let mismatchedURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mismatched-\(UUID().uuidString).mp3")
        try FileManager.default.copyItem(at: wavURL, to: mismatchedURL)
        defer { try? FileManager.default.removeItem(at: mismatchedURL) }

        #expect(Track.isSupported(url: mismatchedURL))

        // Opening directly with AVAudioFile fails due to .mp3 extension on WAV container:
        let directFile = try? AVAudioFile(forReading: mismatchedURL)
        #expect(directFile == nil)

        // AudioFileOpener detects WAV and successfully opens it via alias:
        let audioFile = try AudioFileOpener.openForReading(url: mismatchedURL)
        #expect(audioFile.length > 0)

        // Track.load successfully parses duration
        let track = await Track.load(from: mismatchedURL)
        #expect(abs(track.duration - 1.0) < 0.05)
    }

    @Test("LibraryScanner discovers supported audio files")
    func libraryScannerFindsFiles() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-lib-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let mp3URL = dir.appendingPathComponent("songA.mp3")
        let txtURL = dir.appendingPathComponent("notes.txt")
        try Data("stub".utf8).write(to: mp3URL)
        try Data("ignore".utf8).write(to: txtURL)

        let scan = try LibraryScanner.scanURLs(in: dir)
        #expect(scan.urls.count == 1)
        #expect(scan.urls.first?.lastPathComponent == "songA.mp3")
        #expect(!scan.truncated)
    }

    @Test("IcyDemuxer strips metadata blocks and parses StreamTitle across chunk boundaries")
    func icyDemuxerStripsAndExtractsTitle() {
        let metaint = 8
        var demux = IcyDemuxer(metaint: metaint)

        let audioPart1 = Data([1, 2, 3, 4, 5, 6, 7, 8])
        let metaText = "StreamTitle='Boards of Canada - Roygbiv';"
        var metaBlock = Data(metaText.utf8)
        // Pad to multiple of 16 bytes
        let paddedLen = ((metaBlock.count + 15) / 16) * 16
        metaBlock.append(Data(repeating: 0, count: paddedLen - metaBlock.count))
        let lengthByte = UInt8(paddedLen / 16)
        let audioPart2 = Data([9, 10, 11, 12, 13, 14, 15, 16])

        var combined = Data()
        combined.append(audioPart1)
        combined.append(lengthByte)
        combined.append(metaBlock)
        combined.append(audioPart2)

        // Feed in small 5-byte chunks to verify state across boundaries
        var extractedAudio = Data()
        var titles: [String] = []
        var offset = 0
        while offset < combined.count {
            let end = min(offset + 5, combined.count)
            let chunk = combined.subdata(in: offset..<end)
            extractedAudio.append(demux.feed(chunk) { titles.append($0) })
            offset = end
        }

        #expect(extractedAudio == audioPart1 + audioPart2)
        #expect(titles == ["Boards of Canada - Roygbiv"])
    }

    @Test("StreamPlaylistResolver parses PLS, M3U, and blocks private/local URLs")
    func streamPlaylistResolverAndURLGuard() {
        let pls = """
        [playlist]
        NumberOfEntries=2
        File1=https://ice6.somafm.com/groovesalad-256-mp3
        Title1=SomaFM: Groove Salad
        """
        let resolvedPLS = StreamPlaylistResolver.streamURL(fromPlaylistText: pls)
        #expect(resolvedPLS?.absoluteString == "https://ice6.somafm.com/groovesalad-256-mp3")

        let m3u = """
        #EXTM3U
        #EXTINF:-1,Radio Paradise
        https://stream.radioparadise.com/mp3-128
        """
        let resolvedM3U = StreamPlaylistResolver.streamURL(fromPlaylistText: m3u)
        #expect(resolvedM3U?.absoluteString == "https://stream.radioparadise.com/mp3-128")

        #expect(!StreamPlaylistResolver.isPublicHTTPURL(URL(string: "http://127.0.0.1:8080/stream")!))
        #expect(!StreamPlaylistResolver.isPublicHTTPURL(URL(string: "http://192.168.1.50/live")!))
        #expect(!StreamPlaylistResolver.isPublicHTTPURL(URL(string: "http://localhost/radio")!))
        #expect(StreamPlaylistResolver.isPublicHTTPURL(URL(string: "https://ice6.somafm.com/dronezone-128-mp3")!))
    }

    @Test("StreamDecoder parses audio stream bytes into stereo float PCM buffers")
    func streamDecoderProducesPCM() throws {
        let wavURL = try Self.makeSineWaveFile(durationSeconds: 0.5, sampleRate: 44_100)
        defer { try? FileManager.default.removeItem(at: wavURL) }
        let rawBytes = try Data(contentsOf: wavURL)

        let outFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        var decodedFrames: AVAudioFrameCount = 0

        let decoder = try StreamDecoder(
            typeHint: kAudioFileWAVEType,
            outputFormat: outFormat
        ) { pcm in
            decodedFrames += pcm.frameLength
        }

        // Feed in 4 KB network-sized chunks
        var offset = 0
        while offset < rawBytes.count {
            let end = min(offset + 4096, rawBytes.count)
            decoder.feed(rawBytes.subdata(in: offset..<end))
            offset = end
        }

        #expect(decodedFrames > 10_000)
    }

    @Test("StreamProber validates audio magic bytes and rejects HTML/playlist pages")
    func streamProberValidatesMagicBytes() {
        var mp3Sync = Data(repeating: 0, count: 256)
        mp3Sync[0] = 0xFF
        mp3Sync[1] = 0xFB
        #expect(StreamProber.looksLikeAudio(data: mp3Sync, contentType: "application/octet-stream"))

        var id3Header = Data("ID3".utf8)
        id3Header.append(Data(repeating: 0, count: 253))
        #expect(StreamProber.looksLikeAudio(data: id3Header, contentType: ""))

        let htmlPage = Data("<!DOCTYPE html><html><body>Stream offline</body></html>".utf8)
        #expect(!StreamProber.looksLikeAudio(data: htmlPage, contentType: "text/html"))

        let m3uPlaylist = Data("#EXTM3U\nhttps://example.com/live.mp3".utf8)
        #expect(!StreamProber.looksLikeAudio(data: m3uPlaylist, contentType: "audio/x-mpegurl"))
    }

    @Test("Leaving a 48 kHz stream retunes the render clock")
    @MainActor
    func streamClockRetunesAfter48k() throws {
        let graph = AudioGraph()
        try graph.startIfNeeded()
        defer { graph.stopEngine() }

        graph.adoptStreamSampleRate(48_000)
        graph.reconnectStreamPlayerIfNeeded()
        #expect(graph.streamRenderRate == 48_000)
        #expect(abs(graph.streamSource.outputFormat(forBus: 0).sampleRate - 48_000) < 1)

        graph.adoptStreamSampleRate(44_100)
        let heard = Self.heardPitch(graph: graph, sampleRate: 44_100)
        #expect(abs(heard - 440) < 20)
    }

    /// Plays a 440 Hz tone through the stream ring and returns the pitch at the main mixer.
    /// Pitch is zero crossings per second of audio the tap actually delivered, not per
    /// second of wall clock: the tap hands over ~90 ms blocks, so a wall-clock window
    /// can miss a block and read 5/6 of the true pitch on a busy CI runner.
    @MainActor
    private static func heardPitch(graph: AudioGraph, sampleRate: Double) -> Double {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        // Two seconds, so the measuring window never reaches the end of the tone.
        let frames = AVAudioFrameCount(sampleRate * 2)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for frame in 0..<Int(frames) {
                let sample = sin(Float(frame) * 2 * .pi * 440 / Float(sampleRate)) * 0.4
                channels[0][frame] = sample
                channels[1][frame] = sample
            }
        }
        graph.streamRing.stopAndClear()
        graph.streamRing.write(buffer)
        graph.streamRing.startPlayback()

        let crossings = PitchCount()
        let tapFormat = graph.engine.mainMixerNode.outputFormat(forBus: 0)
        installPitchTap(on: graph.engine.mainMixerNode, format: tapFormat, crossings: crossings)
        Thread.sleep(forTimeInterval: 0.2)
        crossings.lock.lock()
        crossings.hits = 0
        crossings.frames = 0
        crossings.previous = 0
        crossings.lock.unlock()
        Thread.sleep(forTimeInterval: 0.6)
        graph.engine.mainMixerNode.removeTap(onBus: 0)
        graph.streamRing.stopAndClear()
        crossings.lock.lock()
        let hits = crossings.hits
        let counted = crossings.frames
        crossings.lock.unlock()
        guard counted > 0, tapFormat.sampleRate > 0 else { return 0 }
        return Double(hits) / (Double(counted) / tapFormat.sampleRate)
    }
}

private final class PitchCount: @unchecked Sendable {
    var hits = 0
    var frames = 0
    var previous: Float = 0
    let lock = NSLock()
}

/// Formed outside the main actor so the audio tap does not trap on an isolation check.
private func installPitchTap(on node: AVAudioNode, format: AVAudioFormat, crossings: PitchCount) {
    node.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in
        guard let data = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        crossings.lock.lock()
        var previous = crossings.previous
        for index in 0..<count {
            let sample = data[0][index]
            if previous < 0, sample >= 0 { crossings.hits += 1 }
            previous = sample
        }
        crossings.previous = previous
        crossings.frames += count
        crossings.lock.unlock()
    }
}

