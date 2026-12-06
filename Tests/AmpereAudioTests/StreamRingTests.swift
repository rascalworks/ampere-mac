@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import AmpereAudio

@Suite("StreamRing underrun handling")
struct StreamRingTests {
    private static func filledBuffer(frames: AVAudioFrameCount, value: Float) -> AVAudioPCMBuffer {
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        if let channels = buffer.floatChannelData {
            for frame in 0..<Int(frames) {
                channels[0][frame] = value
                channels[1][frame] = value
            }
        }
        return buffer
    }

    @Test("A pull that runs dry plays what is left, pauses the ring, and counts one underrun")
    func underrunPausesRing() {
        let ring = StreamRing(sampleRate: 44_100)
        ring.write(Self.filledBuffer(frames: 512, value: 0.5))
        ring.startPlayback()
        #expect(ring.underrunCount == 0)

        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        out.frameLength = 1024

        let first = ring.render(frameCount: 1024, into: out.mutableAudioBufferList)
        #expect(first == 512)
        #expect(out.floatChannelData![0][511] == 0.5)
        #expect(out.floatChannelData![0][512] == 0)
        #expect(ring.underrunCount == 1)
        #expect(!ring.isPlaybackEnabled)
        #expect(ring.queuedSeconds == 0)

        // Paused: new audio waits for the pipeline to resume playback.
        ring.write(Self.filledBuffer(frames: 2048, value: 0.25))
        #expect(ring.render(frameCount: 1024, into: out.mutableAudioBufferList) == 0)
        #expect(ring.underrunCount == 1)

        ring.startPlayback()
        #expect(ring.render(frameCount: 1024, into: out.mutableAudioBufferList) == 1024)
        #expect(out.floatChannelData![1][0] == 0.25)
        #expect(ring.underrunCount == 1)
        #expect(ring.isPlaybackEnabled)
    }
}
