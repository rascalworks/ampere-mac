import Foundation
import Testing
@testable import AmpereAudio

/// The deck meter used to sit pinned at the top of the scale (worst on the left)
/// because the analysis mapped dB over a range that saturated far too early.
/// These tests pin the replacement to the Web Audio analyser behaviour the
/// Electron build gets its bars from, using pink noise — the closest cheap
/// stand-in for music's ~-3 dB/octave spectrum.
@Suite("Spectrum analysis")
struct SpectrumCaptureTests {
    // MARK: - Helpers

    /// Deterministic white noise so the assertions cannot flake.
    private struct Random {
        private var state: UInt64

        init(seed: UInt64) { state = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407 }

        mutating func next() -> Float {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Float(Int64(bitPattern: state) >> 40) / Float(1 << 23) - 1
        }
    }

    /// Paul Kellett's pink-noise filter: white noise shaped to ≈ -3 dB/octave.
    private static func pinkNoise(seconds: Double, sampleRate: Double = 44_100, rms: Float = 0.1) -> [Float] {
        var random = Random(seed: 0x9E3779B9)
        var b0: Float = 0, b1: Float = 0, b2: Float = 0
        var b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
        var samples = [Float]()
        samples.reserveCapacity(Int(seconds * sampleRate))

        for _ in 0..<Int(seconds * sampleRate) {
            let white = random.next()
            b0 = 0.99886 * b0 + white * 0.0555179
            b1 = 0.99332 * b1 + white * 0.0750759
            b2 = 0.96900 * b2 + white * 0.1538520
            b3 = 0.86650 * b3 + white * 0.3104856
            b4 = 0.55000 * b4 + white * 0.5329522
            b5 = -0.7616 * b5 - white * 0.0168980
            samples.append((b0 + b1 + b2 + b3 + b4 + b5 + b6 + white * 0.5362) * 0.11)
            b6 = white * 0.115926
        }

        let measured = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
        let gain = measured > 0 ? rms / measured : 0
        return samples.map { $0 * gain }
    }

    private static func tone(hertz: Float, seconds: Double, sampleRate: Double = 44_100, amplitude: Float = 0.25) -> [Float] {
        (0..<Int(seconds * sampleRate)).map {
            amplitude * sin(2 * .pi * hertz * Float($0) / Float(sampleRate))
        }
    }

    /// Feeds `samples` through the tap the way `AudioGraph` does and returns the
    /// last frame.
    private static func analyze(_ samples: [Float], blockSize: Int = SpectrumCapture.tapBufferSize) -> AnalysisFrame {
        let capture = SpectrumCapture()
        var frame = AnalysisFrame.silent
        var offset = 0
        while offset < samples.count {
            let end = min(offset + blockSize, samples.count)
            let block = Array(samples[offset..<end])
            frame = block.withUnsafeBufferPointer { buffer in
                capture.analyze(
                    left: buffer.baseAddress!,
                    right: nil,
                    frameCount: block.count,
                    sampleRate: 44_100
                )
            }
            offset = end
        }
        return frame
    }

    // MARK: - Tests

    @Test("Silence reports no signal and the display floor")
    func silenceIsFloor() {
        let frame = Self.analyze([Float](repeating: 0, count: 8192))
        #expect(!frame.active)
        #expect(frame.bars.allSatisfy { $0 == 0.05 })
        #expect(frame.timeMono.allSatisfy { $0 == 128 })
    }

    @Test("Pink noise fills the scale without pinning any band", arguments: [Float(0.03), 0.1, 0.2, 0.32])
    func pinkNoiseStaysInRange(rms: Float) {
        let frame = Self.analyze(Self.pinkNoise(seconds: 0.5, rms: rms))

        #expect(frame.active)
        let loudest = frame.bars.max() ?? 0
        let quietest = frame.bars.min() ?? 0
        // Nothing may sit on the ceiling, whatever the mastering level — this is
        // the "bars pegged at maximum" bug being fixed.
        #expect(loudest < 0.95)
        // ...and nothing may sit on the floor, i.e. the bars track the music.
        #expect(quietest > 0.18)
        // The 1/f tilt keeps bass from swamping the treble.
        #expect(loudest - quietest < 0.45)
    }

    @Test("The auto-ranged meter reads the same at any mastering level")
    func levelsAreIndependentOfAbsoluteLevel() {
        // The auto-ranging window is what keeps a loud, limited stream from
        // pinning the meter; the flip side is that the same spectrum must read
        // the same whether it arrives at -30 dBFS or -10 dBFS.
        let quiet = Self.analyze(Self.pinkNoise(seconds: 0.5, rms: 0.03)).bars
        let loud = Self.analyze(Self.pinkNoise(seconds: 0.5, rms: 0.32)).bars
        let drift = zip(quiet, loud).map { abs($0 - $1) }.max() ?? 0
        #expect(drift < 0.12, "largest band drift \(drift)")
    }

    @Test("A loud, densely-limited master does not peg the meter")
    func loudMasterDoesNotPin() {
        // Soft-clipped pink noise stands in for a loud, heavily-limited radio
        // stream: dense across the whole spectrum with very little headroom.
        let samples = Self.pinkNoise(seconds: 0.5, rms: 0.45).map { tanh($0 * 1.6) }
        let frame = Self.analyze(samples)

        #expect(frame.active)
        #expect((frame.bars.max() ?? 0) < 0.95)
        // There must be real shape and headroom, not a flat wall at the top.
        #expect((frame.bars.max() ?? 0) - (frame.bars.min() ?? 0) > 0.05)
    }

    @Test("A tone peaks in the band that contains it")
    func tonePeaksInItsBand() {
        let frame = Self.analyze(Self.tone(hertz: 1000, seconds: 0.5))

        let peak = frame.bars.enumerated().max { $0.element < $1.element }?.offset ?? -1
        // 1 kHz lands in band 12 of the 40 Hz ... 16 kHz log layout.
        #expect(abs(peak - 12) <= 1, "peaked at band \(peak)")
        // A narrow tone is a genuine peak, so the auto-ranged meter puts it at
        // the top — but it must clearly stand above its neighbours and the floor.
        #expect(frame.bars[12] > 0.6)
        #expect(frame.bars[12] > frame.bars[10] + 0.3)
        #expect(frame.bars[12] > frame.bars[14] + 0.3)
    }

    @Test("The 1024-frame tap still resolves a 2048-point FFT window")
    func rollingHistoryFillsTheFftWindow() {
        // Small blocks force the rolling history to assemble the FFT window.
        let block = Self.analyze(Self.tone(hertz: 1000, seconds: 0.2), blockSize: 256)
        let reference = Self.analyze(Self.tone(hertz: 1000, seconds: 0.2))
        let blockPeak = block.bars.enumerated().max { $0.element < $1.element }?.offset ?? -1
        let referencePeak = reference.bars.enumerated().max { $0.element < $1.element }?.offset ?? -1
        #expect(blockPeak == referencePeak)
        // The window is assembled from the rolling history either way, so the
        // block size must not change where the tone lands.
        #expect(block.bars[blockPeak] > 0.6)
        #expect(reference.bars[referencePeak] > 0.6)
    }

    @Test("Band levels move when the signal changes")
    func levelsFollowTheSignal() {
        // A bass tone and a treble tone must not read the same: the meter's job
        // is to show where the energy is, not just that there is any.
        let bass = Self.analyze(Self.tone(hertz: 100, seconds: 0.3, amplitude: 0.4))
        let treble = Self.analyze(Self.tone(hertz: 8000, seconds: 0.3, amplitude: 0.4))
        let bassPeak = bass.bars.enumerated().max { $0.element < $1.element }?.offset ?? -1
        let treblePeak = treble.bars.enumerated().max { $0.element < $1.element }?.offset ?? -1
        #expect(bassPeak < treblePeak, "bass peaked at \(bassPeak), treble at \(treblePeak)")
    }
}
