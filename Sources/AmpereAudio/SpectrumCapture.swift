import Accelerate
import Foundation
import os

/// A single analysis frame produced by the real-time audio tap.
///
/// `bars` and `wave` feed the SwiftUI spectrum/scope views; the `time*` byte
/// arrays use the exact `AnalyserNode.getByteTimeDomainData` layout that
/// Butterchurn's `render({ audioLevels })` expects (unsigned 8-bit, silence at
/// 128), so the native MilkDrop host can be driven without a Web Audio graph.
public struct AnalysisFrame: Sendable {
    /// 24 log-spaced bands, display-normalized to `0 ... 1` (floor `0.05`).
    public var bars: [Float]
    /// 64 downsampled waveform points, `-1 ... 1`.
    public var wave: [Float]
    /// 1024 time-domain bytes (mono).
    public var timeMono: [UInt8]
    public var timeLeft: [UInt8]
    public var timeRight: [UInt8]
    public var active: Bool

    public static let silent = AnalysisFrame(
        bars: Array(repeating: 0.05, count: SpectrumCapture.bandCount),
        wave: Array(repeating: 0, count: SpectrumCapture.waveCount),
        timeMono: Array(repeating: 128, count: SpectrumCapture.timeCount),
        timeLeft: Array(repeating: 128, count: SpectrumCapture.timeCount),
        timeRight: Array(repeating: 128, count: SpectrumCapture.timeCount),
        active: false
    )
}

/// Lock-protected bridge between the real-time tap (writer) and the main actor
/// (reader). Keeping the tap's only capture a plain `Sendable` object is what
/// removes the `@MainActor` data-race warnings from the audio thread.
///
/// The analysis follows a Web Audio `AnalyserNode`:
///
/// * a 2048-point FFT (21.5 Hz bins at 44.1 kHz) windowed with a Blackman
///   window, the window Chrome uses by default;
/// * magnitudes converted to dBFS and averaged per band, the way the analyser
///   reports its bins;
/// * true log-spaced bands (constant ratio per band) rather than the analyser's
///   power-curve bin ranges, plus a 1/f ("pink") tilt so music — whose energy
///   falls ~3 dB per octave — reads as a flat, responsive spectrum instead of
///   pinning the bass bands to the top of the scale;
/// * an auto-ranging display window centred on a slow-moving reference, so the
///   meter stays lively on loud, limited material instead of sitting at the top.
///
/// The tap itself keeps a fixed 1024-frame buffer: the FFT window is assembled
/// from a rolling history so raising the FFT resolution does not add latency to
/// what the meter shows.
public final class SpectrumCapture: @unchecked Sendable {
    /// Frames requested from `AVAudioNode.installTap`. Decoupled from `fftSize`
    /// so the meter reacts every ~23 ms even though the FFT spans 2048 samples.
    public static let tapBufferSize = 1024
    public static let bandCount = 24
    public static let waveCount = 64
    public static let timeCount = 1024
    static let fftSize = 2048

    /// Bottom of the dB range the band means are clamped to. The analyser's
    /// `minDecibels` is -100 dBFS; a loud master never gets near it.
    private static let minDecibels: Float = -100
    /// Overall band span: sub-bass up to the 16 kHz fader on the deck.
    private static let lowBandHertz: Float = 40
    private static let highBandHertz: Float = 16_000
    /// Below this peak amplitude the frame is treated as silence.
    private static let silencePeak: Float = 0.0008
    private static let displayFloor: Float = 0.05
    private static let displayCeiling: Float = 0.98

    // MARK: Auto-ranging display window
    //
    // A fixed dB window over the whole `-100 ... 0 dBFS` range makes a loud,
    // heavily-limited master (internet radio, most modern music) read as a wall
    // pinned near the top, with barely any up-and-down movement: everything sits
    // within the last few dB of the span. Instead the display is a narrow window
    // centred on a slow-moving reference that follows the music's current
    // average level, so both quiet and loud material fill the scale and the
    // per-band differences — the actual shape of the spectrum — stay visible.
    private static let displayCenter: Float = 0.5
    /// dB spanned by the full height of the meter.
    private static let displayWindowDecibels: Float = 34
    /// How fast the reference chases a rising vs. falling average. Attack is
    /// quicker so the meter re-centres when the music gets louder; the slow
    /// release keeps quiet passages from collapsing the scale.
    private static let referenceAttack: Float = 0.2
    private static let referenceRelease: Float = 0.04

    /// Clamped band mean (dBFS) the display window is currently centred on.
    private var referenceDb: Float = -60
    private var referenceReady = false
    /// Per-band dB scratch, reused so the tap never allocates per frame.
    private var bandDbScratch = [Float](repeating: -100, count: SpectrumCapture.bandCount)

    private let lock = OSAllocatedUnfairLock(initialState: AnalysisFrame.silent)

    /// Scratch filled on the tap thread, then swapped with the published frame.
    /// The hot path never allocates: both frames are sized once.
    private var scratchBars = [Float](repeating: 0.05, count: SpectrumCapture.bandCount)
    private var scratchWave = [Float](repeating: 0, count: SpectrumCapture.waveCount)
    private var scratchMono = [UInt8](repeating: 128, count: SpectrumCapture.timeCount)
    private var scratchLeft = [UInt8](repeating: 128, count: SpectrumCapture.timeCount)
    private var scratchRight = [UInt8](repeating: 128, count: SpectrumCapture.timeCount)

    // FFT scratch. Only ever touched inside `analyze`, which runs serialized on
    // the single real-time tap thread.
    private let log2n: vDSP_Length
    private let fftSetup: FFTSetup?
    private let window: [Float]
    private var windowed: [Float]
    private var realp: [Float]
    private var imagp: [Float]
    private var magnitudes: [Float]

    /// Rolling history of the newest `fftSize` mono/window input samples.
    private var historyLeft: [Float]
    private var historyRight: [Float]
    private var historyCount = 0
    private var historyWrite = 0

    /// Band edges in Hz, log-spaced (constant ratio) across the audible range.
    private let bandEdgeHertz: [Float]

    public init() {
        log2n = vDSP_Length(round(log2(Float(Self.fftSize))))
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))

        var window = [Float](repeating: 0, count: Self.fftSize)
        vDSP_blkman_window(&window, vDSP_Length(Self.fftSize), 0)
        self.window = window

        windowed = [Float](repeating: 0, count: Self.fftSize)
        realp = [Float](repeating: 0, count: Self.fftSize / 2)
        imagp = [Float](repeating: 0, count: Self.fftSize / 2)
        magnitudes = [Float](repeating: 0, count: Self.fftSize / 2)
        historyLeft = [Float](repeating: 0, count: Self.fftSize)
        historyRight = [Float](repeating: 0, count: Self.fftSize)

        var edges = [Float](repeating: 0, count: Self.bandCount + 1)
        for i in 0...Self.bandCount {
            let ratio = Float(i) / Float(Self.bandCount)
            edges[i] = Self.lowBandHertz * powf(Self.highBandHertz / Self.lowBandHertz, ratio)
        }
        bandEdgeHertz = edges
    }

    deinit {
        if let fftSetup {
            vDSP_destroy_fftsetup(fftSetup)
        }
    }

    public func store(_ frame: AnalysisFrame) {
        lock.withLockUnchecked { published in
            Self.assign(frame.bars, &published.bars)
            Self.assign(frame.wave, &published.wave)
            Self.assign(frame.timeMono, &published.timeMono)
            Self.assign(frame.timeLeft, &published.timeLeft)
            Self.assign(frame.timeRight, &published.timeRight)
            published.active = frame.active
        }
    }

    /// Copies the published frame into `dest` while the lock is held, so the
    /// caller keeps its own fixed buffers and never shares storage with the tap.
    /// Pass `includeTimeDomain: false` when no consumer needs the 3 × 1024
    /// MilkDrop time-domain byte buffers.
    public func copyLatest(into dest: inout AnalysisFrame, includeTimeDomain: Bool = true) {
        lock.withLockUnchecked { published in
            Self.assign(published.bars, &dest.bars)
            Self.assign(published.wave, &dest.wave)
            if includeTimeDomain {
                Self.assign(published.timeMono, &dest.timeMono)
                Self.assign(published.timeLeft, &dest.timeLeft)
                Self.assign(published.timeRight, &dest.timeRight)
            }
            dest.active = published.active
        }
    }

    public func latest() -> AnalysisFrame {
        var copy = AnalysisFrame.silent
        copyLatest(into: &copy)
        return copy
    }

    /// Fills the published frame from the tap without allocating. The previous
    /// published buffers become the next scratch, so memory stays at two frames.
    func ingest(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Float
    ) {
        fillScratch(left: left, right: right, frameCount: frameCount, sampleRate: sampleRate)
        lock.withLockUnchecked { published in
            swap(&published.bars, &scratchBars)
            swap(&published.wave, &scratchWave)
            swap(&published.timeMono, &scratchMono)
            swap(&published.timeLeft, &scratchLeft)
            swap(&published.timeRight, &scratchRight)
            let active = published.active
            published.active = scratchActive
            scratchActive = active
        }
    }

    private var scratchActive = false

    private static func assign<T>(_ source: [T], _ dest: inout [T]) {
        if dest.count != source.count {
            dest = source
            return
        }
        let count = source.count
        guard count > 0 else { return }
        source.withUnsafeBufferPointer { srcBuf in
            dest.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else { return }
                dstBase.update(from: srcBase, count: count)
            }
        }
    }

    /// Computes an `AnalysisFrame` from non-interleaved stereo PCM.
    ///
    /// Only ever called from the tap thread.
    func analyze(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Float
    ) -> AnalysisFrame {
        fillScratch(left: left, right: right, frameCount: frameCount, sampleRate: sampleRate)
        return AnalysisFrame(
            bars: scratchBars,
            wave: scratchWave,
            timeMono: scratchMono,
            timeLeft: scratchLeft,
            timeRight: scratchRight,
            active: scratchActive
        )
    }

    /// Writes one analysis frame into the reusable scratch buffers.
    private func fillScratch(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Float
    ) {
        appendHistory(left: left, right: right, frameCount: frameCount)

        // Newest `timeCount` samples, oldest first, as the analyser reports them.
        let newest = min(historyCount, Self.timeCount)
        let mask = Self.fftSize - 1
        var peak: Float = 0

        historyLeft.withUnsafeBufferPointer { hLeft in
            historyRight.withUnsafeBufferPointer { hRight in
                guard let lPtr = hLeft.baseAddress, let rPtr = hRight.baseAddress else { return }
                scratchLeft.withUnsafeMutableBufferPointer { sLeft in
                    scratchRight.withUnsafeMutableBufferPointer { sRight in
                        scratchMono.withUnsafeMutableBufferPointer { sMono in
                            guard let sl = sLeft.baseAddress, let sr = sRight.baseAddress, let sm = sMono.baseAddress else { return }
                            var idx = (historyWrite - newest) & mask
                            var i = 0
                            while i < newest {
                                let l = lPtr[idx]
                                let r = rPtr[idx]
                                sl[i] = Self.byte(from: l)
                                sr[i] = Self.byte(from: r)
                                sm[i] = Self.byte(from: (l + r) * 0.5)
                                let al = l < 0 ? -l : l
                                let ar = r < 0 ? -r : r
                                if al > peak { peak = al }
                                if ar > peak { peak = ar }
                                idx = (idx &+ 1) & mask
                                i &+= 1
                            }
                            while i < Self.timeCount {
                                sm[i] = 128
                                sl[i] = 128
                                sr[i] = 128
                                i &+= 1
                            }
                        }
                    }
                }

                let waveStep = max(1, newest / Self.waveCount)
                let maxSample = max(0, newest - 1)
                scratchWave.withUnsafeMutableBufferPointer { sWave in
                    guard let sw = sWave.baseAddress else { return }
                    var i = 0
                    while i < Self.waveCount {
                        let offset = min(maxSample, i * waveStep)
                        let idx = (historyWrite - (newest - offset)) & mask
                        sw[i] = max(-1, min(1, lPtr[idx] * 2.2))
                        i &+= 1
                    }
                }
            }
        }

        scratchActive = peak > Self.silencePeak
        if !scratchActive {
            var i = 0
            while i < Self.bandCount {
                scratchBars[i] = Self.displayFloor
                i &+= 1
            }
        }

        if scratchActive, let fftSetup {
            // Newest `fftSize` samples (zero-padded until the history fills),
            // assembled via vDSP to stay fast even in unoptimized Debug builds.
            let available = min(historyCount, Self.fftSize)
            let zeroCount = Self.fftSize - available
            historyLeft.withUnsafeBufferPointer { hLeft in
                historyRight.withUnsafeBufferPointer { hRight in
                    window.withUnsafeBufferPointer { winBuf in
                        windowed.withUnsafeMutableBufferPointer { outBuf in
                            guard let lPtr = hLeft.baseAddress,
                                  let rPtr = hRight.baseAddress,
                                  let wPtr = winBuf.baseAddress,
                                  let oPtr = outBuf.baseAddress else { return }
                            if zeroCount > 0 {
                                memset(oPtr, 0, zeroCount * MemoryLayout<Float>.size)
                            }
                            if available > 0 {
                                let startIdx = (historyWrite - available) & mask
                                let firstPart = min(available, Self.fftSize - startIdx)
                                let secondPart = available - firstPart
                                var half: Float = 0.5
                                vDSP_vadd(lPtr.advanced(by: startIdx), 1, rPtr.advanced(by: startIdx), 1, oPtr.advanced(by: zeroCount), 1, vDSP_Length(firstPart))
                                if secondPart > 0 {
                                    vDSP_vadd(lPtr, 1, rPtr, 1, oPtr.advanced(by: zeroCount + firstPart), 1, vDSP_Length(secondPart))
                                }
                                vDSP_vsmul(oPtr.advanced(by: zeroCount), 1, &half, oPtr.advanced(by: zeroCount), 1, vDSP_Length(available))
                                vDSP_vmul(oPtr.advanced(by: zeroCount), 1, wPtr.advanced(by: zeroCount), 1, oPtr.advanced(by: zeroCount), 1, vDSP_Length(available))
                            }
                        }
                    }
                }
            }

            realp.withUnsafeMutableBufferPointer { realBuffer in
                imagp.withUnsafeMutableBufferPointer { imagBuffer in
                    var split = DSPSplitComplex(
                        realp: realBuffer.baseAddress!,
                        imagp: imagBuffer.baseAddress!
                    )
                    windowed.withUnsafeBytes { raw in
                        let reinterpreted = raw.bindMemory(to: DSPComplex.self)
                        vDSP_ctoz(reinterpreted.baseAddress!, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.fftSize / 2))
                }
            }

            bandLevels(into: &scratchBars, sampleRate: sampleRate)
        }
    }

    // MARK: - Private

    private func appendHistory(left: UnsafePointer<Float>, right: UnsafePointer<Float>?, frameCount: Int) {
        guard frameCount > 0 else { return }
        let rightPtr = right ?? left
        let copyCount = min(frameCount, Self.fftSize)
        let srcOffset = frameCount - copyCount

        let firstPart = min(copyCount, Self.fftSize - historyWrite)
        let secondPart = copyCount - firstPart

        historyLeft.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            base.advanced(by: historyWrite).update(from: left.advanced(by: srcOffset), count: firstPart)
            if secondPart > 0 {
                base.update(from: left.advanced(by: srcOffset + firstPart), count: secondPart)
            }
        }
        historyRight.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            base.advanced(by: historyWrite).update(from: rightPtr.advanced(by: srcOffset), count: firstPart)
            if secondPart > 0 {
                base.update(from: rightPtr.advanced(by: srcOffset + firstPart), count: secondPart)
            }
        }

        historyWrite = (historyWrite + copyCount) & (Self.fftSize - 1)
        historyCount = min(Self.fftSize, historyCount + copyCount)
    }

    /// Ring index of the sample `age` frames behind the newest one (`age = 1`).
    private func historyIndex(age: Int) -> Int {
        (historyWrite - age + Self.fftSize) % Self.fftSize
    }

    /// Averages each log band in the dB domain, applying the 1/f tilt so the
    /// bass does not swamp the rest of the spectrum, then maps the result into a
    /// 40 dB display window centred on a slow-moving auto-range reference.
    private func bandLevels(into bars: inout [Float], sampleRate: Float) {
        bandDecibels(into: &bandDbScratch, sampleRate: sampleRate)

        var sum: Float = 0
        for value in bandDbScratch { sum += value }
        let meanDb = sum / Float(Self.bandCount)

        // Slide the reference toward the music's current average level. The
        // first active frame seeds it so the meter never swings up from a cold
        // start.
        if referenceReady {
            let factor = meanDb > referenceDb ? Self.referenceAttack : Self.referenceRelease
            referenceDb += (meanDb - referenceDb) * factor
        } else {
            referenceDb = meanDb
            referenceReady = true
        }

        for band in 0..<Self.bandCount {
            let level = Self.displayCenter + (bandDbScratch[band] - referenceDb) / Self.displayWindowDecibels
            bars[band] = max(Self.displayFloor, min(Self.displayCeiling, level))
        }
    }

    /// Mean dBFS of each log band for the magnitudes left by the most recent
    /// `analyze`, with the 1/f tilt applied. Clamped to `minDecibels` so a silent
    /// band cannot drag a reference average toward -infinity. Separated from the
    /// display mapping here so the auto-range can be calibrated on its own.
    func bandDecibels(into decibels: inout [Float], sampleRate: Float) {
        // vDSP's real FFT packs a factor of two; normalize to an amplitude.
        let scale = 2.0 / Float(Self.fftSize)
        let binWidth = sampleRate / Float(Self.fftSize)
        let maxBin = Self.fftSize / 2 - 2
        let reference = Self.lowBandHertz

        for band in 0..<Self.bandCount {
            // `ceil` on the low edge keeps bins that sit below the band (e.g.
            // the 21 Hz bin under the 40 Hz band) out of the average — they are
            // in the pink filter's inaccurate corner and read far too hot.
            var startBin = Int((bandEdgeHertz[band] / binWidth).rounded(.up))
            var endBin = Int((bandEdgeHertz[band + 1] / binWidth).rounded(.up))
            startBin = max(1, min(maxBin - 1, startBin))
            // Keep every band at least two bins wide so the low bands are not a
            // single noisy bin at this FFT resolution.
            endBin = max(startBin + 2, min(maxBin, endBin))

            var total: Float = 0
            for bin in startBin...endBin {
                let hertz = Float(bin) * binWidth
                let tilt = sqrt(max(hertz, reference) / reference)
                let amplitude = magnitudes[bin] * scale * tilt
                let decibels = 20 * log10(max(amplitude, 1e-7))
                total += max(Self.minDecibels, decibels)
            }
            decibels[band] = total / Float(endBin - startBin + 1)
        }
    }

    private static func byte(from sample: Float) -> UInt8 {
        let clamped = max(-1, min(1, sample))
        return UInt8(max(0, min(255, Int((clamped * 127.0) + 128.0))))
    }
}
