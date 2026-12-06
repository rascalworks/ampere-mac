import Accelerate
@preconcurrency import AVFoundation
import Foundation
import Observation

/// The render block runs on the audio thread. Forming it inside `AudioGraph`
/// would isolate it to the main actor and trap with SIGTRAP on the first pull.
private func makeStreamSource(format: AVAudioFormat, ring: StreamRing) -> AVAudioSourceNode {
    AVAudioSourceNode(format: format) { isSilence, _, frameCount, abl in
        let rendered = ring.render(frameCount: frameCount, into: abl)
        isSilence.pointee = ObjCBool(rendered == 0)
        return noErr
    }
}

/// Owns the core `AVAudioEngine` topology, 10-band equalizer (`AVAudioUnitEQ`),
/// and real-time spectrum/waveform tap for Ampere.
///
/// Node graph:
/// ```
/// filePlayer   ──►
///                 sourceMixer ──► equalizerNode ──► analysisMixer ──► mainMixerNode ──► outputNode
/// streamSource ──► streamMixer ──►
/// ```
@MainActor
@Observable
public final class AudioGraph {
    public struct EQPreset: Sendable {
        public let name: String
        /// Slider values in `0 ... 100` where `50` = `0 dB` (`-12 dB ... +12 dB`).
        public let preamp: Double
        public let bands: [Double] // 9 bands: 60, 170, 310, 600, 1K, 3K, 6K, 12K, 16K
    }

    public static let eqFrequencies: [Float] = [60, 170, 310, 600, 1000, 3000, 6000, 12000, 16000]
    public static let eqLabels: [String] = ["60", "170", "310", "600", "1K", "3K", "6K", "12K", "16K"]

    public static let eqPresets: [EQPreset] = [
        EQPreset(name: "Flat", preamp: 50, bands: [50, 50, 50, 50, 50, 50, 50, 50, 50]),
        EQPreset(name: "Bass", preamp: 58, bands: [80, 72, 62, 42, 40, 44, 50, 40, 36]),
        EQPreset(name: "Treble", preamp: 52, bands: [38, 42, 48, 54, 60, 70, 78, 82, 84]),
        EQPreset(name: "Loud", preamp: 60, bands: [74, 66, 42, 40, 38, 58, 70, 74, 70]),
        EQPreset(name: "Vocal", preamp: 52, bands: [40, 38, 44, 62, 74, 76, 64, 48, 42])
    ]

    @ObservationIgnored public let engine = AVAudioEngine()
    @ObservationIgnored public let filePlayer = AVAudioPlayerNode()
    /// Pull-based internet-radio output. The render thread reads `streamRing` directly.
    @ObservationIgnored public let streamRing: StreamRing
    @ObservationIgnored public let streamMixer = AVAudioMixerNode()
    @ObservationIgnored var streamSource: AVAudioSourceNode
    /// Ignores engine reconfiguration restarts while the stream node is switching sample rate.
    @ObservationIgnored public var suppressConfigurationRestartUntil: TimeInterval = 0
    /// Sample rate the stream render block was created with. `outputFormat` follows the
    /// connection and can report 44.1 kHz while this block is still pulling at 48 kHz.
    @ObservationIgnored public private(set) var streamRenderRate: Double = 44_100
    @ObservationIgnored public let sourceMixer = AVAudioMixerNode()
    @ObservationIgnored public let equalizerNode = AVAudioUnitEQ(numberOfBands: 9)
    @ObservationIgnored public let analysisMixer = AVAudioMixerNode()

    /// Fixed stereo float PCM format that internet radio streams are converted into.
    @ObservationIgnored public let streamFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!

    /// Default stereo processing format used before the first local file is loaded.
    public var defaultFormat: AVAudioFormat { streamFormat }

    // MARK: - Equalizer State (0...100 slider scale)

    public var eqEnabled: Bool = true {
        didSet {
            equalizerNode.bypass = !eqEnabled
            applyEQToNode()
        }
    }

    public var presetIndex: Int = 0
    public var currentPresetName: String { Self.eqPresets[presetIndex].name }

    /// Preamp slider in `0...100` (`50` = `0 dB`, maps to `-12...+12 dB`).
    public var preampSlider: Double = 50 {
        didSet { applyEQToNode() }
    }

    /// 9 frequency band sliders (`60 Hz ... 16 kHz`) in `0...100` (`50` = `0 dB`).
    public var bandSliders: [Double] = Array(repeating: 50, count: 9) {
        didSet { applyEQToNode() }
    }

    // MARK: - Real-Time Spectrum & Waveform State

    /// 24 normalized frequency bars (`0.0 ... 1.0`) for LCD & Grid visualizers.
    public private(set) var spectrumBars: [Float] = Array(repeating: 0.05, count: SpectrumCapture.bandCount)
    /// 64 normalized waveform samples (`-1.0 ... 1.0`) for scope visualizer.
    public private(set) var waveformSamples: [Float] = Array(repeating: 0, count: SpectrumCapture.waveCount)
    public private(set) var hasActiveSignal: Bool = false

    /// Lock-protected analysis bridge written by the real-time tap and read here
    /// and by the native MilkDrop host. Keeping the buffer as a plain
    /// `Sendable` object is what keeps the audio thread free of actor hops.
    @ObservationIgnored public let capture = SpectrumCapture()

    /// One reused frame for the display pump. `copyLatest` fills it in place.
    @ObservationIgnored private var displayFrame = AnalysisFrame.silent
    /// Scratch buffer for smoothed bars so we assign `spectrumBars` once per
    /// tick instead of triggering 24 separate `@Observable` mutations.
    @ObservationIgnored private var smoothedBars: [Float] = Array(repeating: 0.05, count: SpectrumCapture.bandCount)
    /// True once silent bars and waveform have fully decayed to their floor,
    /// letting idle ticks skip all `@Observable` writes.
    @ObservationIgnored private var settledIdle = true
    @ObservationIgnored private var tapInstalled = false
    @ObservationIgnored nonisolated(unsafe) private var pumpTimer: Timer?
    /// Extra listeners fed the exact frame behind `spectrumBars`. The MilkDrop
    /// host and native CALayer meters use this so they stay in sync without
    /// triggering SwiftUI ViewGraph updates.
    @ObservationIgnored private var analysisObservers: [UUID: (needsTimeDomain: Bool, handler: (AnalysisFrame) -> Void)] = [:]
    @ObservationIgnored private var configurationObservers: [() -> Void] = []
    @ObservationIgnored nonisolated(unsafe) private var configObserver: NSObjectProtocol?

    public var onConfigurationChange: (() -> Void)? {
        get { configurationObservers.first }
        set {
            configurationObservers.removeAll()
            if let newValue { configurationObservers.append(newValue) }
        }
    }

    public init() {
        streamRing = StreamRing(sampleRate: 44_100)
        streamSource = makeStreamSource(format: streamFormat, ring: streamRing)

        engine.attach(filePlayer)
        engine.attach(streamSource)
        engine.attach(streamMixer)
        engine.attach(sourceMixer)
        engine.attach(equalizerNode)
        engine.attach(analysisMixer)

        for (index, freq) in Self.eqFrequencies.enumerated() {
            let band = equalizerNode.bands[index]
            band.filterType = .parametric
            band.frequency = freq
            band.bandwidth = 1.0
            band.gain = 0.0
            band.bypass = false
        }
        equalizerNode.globalGain = 0.0
        equalizerNode.bypass = false

        engine.connect(filePlayer, to: sourceMixer, format: streamFormat)
        engine.connect(streamSource, to: streamMixer, format: streamFormat)
        engine.connect(streamMixer, to: sourceMixer, format: streamFormat)
        engine.connect(sourceMixer, to: equalizerNode, format: nil)
        engine.connect(equalizerNode, to: analysisMixer, format: nil)
        engine.connect(analysisMixer, to: engine.mainMixerNode, format: nil)

        engine.prepare()
        installAnalysisTapIfNeeded()
        startAnalysisPump()

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                for observer in self.configurationObservers {
                    observer()
                }
            }
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        pumpTimer?.invalidate()
    }

    public func cycleEQPreset() {
        presetIndex = (presetIndex + 1) % Self.eqPresets.count
        let preset = Self.eqPresets[presetIndex]
        preampSlider = preset.preamp
        bandSliders = preset.bands
        if !eqEnabled { eqEnabled = true }
    }

    private func applyEQToNode() {
        guard eqEnabled else {
            equalizerNode.globalGain = 0
            for band in equalizerNode.bands { band.gain = 0 }
            return
        }
        equalizerNode.globalGain = Float((preampSlider - 50.0) / 50.0 * 12.0)
        for i in 0..<min(bandSliders.count, equalizerNode.bands.count) {
            equalizerNode.bands[i].gain = Float((bandSliders[i] - 50.0) / 50.0 * 12.0)
        }
    }

    private func installAnalysisTapIfNeeded() {
        guard !tapInstalled else { return }
        let format = analysisMixer.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        tapInstalled = true

        let capture = self.capture
        let tapBlock = Self.makeAnalysisTapBlock(capture: capture)
        analysisMixer.installTap(
            onBus: 0,
            bufferSize: AVAudioFrameCount(SpectrumCapture.tapBufferSize),
            format: format,
            block: tapBlock
        )
    }

    /// Builds the real-time tap. The only thing captured is a `Sendable`
    /// analysis buffer, so no `@MainActor` state crosses onto the audio thread.
    private nonisolated static func makeAnalysisTapBlock(capture: SpectrumCapture) -> AVAudioNodeTapBlock {
        return { buffer, _ in
            guard let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }

            let left = channelData[0]
            let right = buffer.format.channelCount > 1 ? channelData[1] : nil
            capture.ingest(
                left: left,
                right: right,
                frameCount: frameCount,
                sampleRate: Float(buffer.format.sampleRate)
            )
        }
    }

    /// Drives the observable spectrum/waveform state from the lock-protected
    /// capture at 30 Hz. A plain timer keeps the audio thread untouched and
    /// makes this pump the single source of truth for every spectrum consumer
    /// (deck meter, grid visualizer, menu bar, MilkDrop host).
    private func startAnalysisPump() {
        guard pumpTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshFromCapture()
            }
        }
        timer.tolerance = 0.005
        RunLoop.main.add(timer, forMode: .common)
        pumpTimer = timer
    }

    /// Pulls the newest frame into the observable display state.
    /// Fast attack / slow release gives the bars their snap without jitter.
    private func refreshFromCapture() {
        let hasObservers = !analysisObservers.isEmpty
        let needsTimeDomain = analysisObservers.values.contains { $0.needsTimeDomain }
        capture.copyLatest(into: &displayFrame, includeTimeDomain: needsTimeDomain)

        if !displayFrame.active && settledIdle && !hasObservers {
            return
        }

        if hasActiveSignal != displayFrame.active {
            hasActiveSignal = displayFrame.active
        }

        var barsChanged = false
        var allAtFloor = !displayFrame.active
        var i = 0
        let barCount = smoothedBars.count
        while i < barCount {
            let current = smoothedBars[i]
            let next: Float
            if displayFrame.active {
                let target = displayFrame.bars[i]
                let factor: Float = target > current ? 0.85 : 0.52
                next = current + (target - current) * factor
            } else {
                next = max(0.05, current * 0.5)
                if next > 0.0505 {
                    allAtFloor = false
                }
            }
            if abs(next - current) > 1e-4 {
                smoothedBars[i] = next
                barsChanged = true
            }
            i &+= 1
        }

        if barsChanged {
            spectrumBars = smoothedBars
        }

        if displayFrame.active {
            settledIdle = false
            waveformSamples = displayFrame.wave
        } else if !settledIdle {
            if allAtFloor {
                var j = 0
                while j < barCount { smoothedBars[j] = 0.05; j &+= 1 }
                spectrumBars = smoothedBars
                waveformSamples = Array(repeating: 0, count: SpectrumCapture.waveCount)
                settledIdle = true
            } else {
                waveformSamples = displayFrame.wave
            }
        }

        if hasObservers {
            for entry in analysisObservers.values {
                entry.handler(displayFrame)
            }
        }
    }

    /// Adds a listener fed every analysis frame, synchronously, from the same
    /// tick that refreshes `spectrumBars`. Returns a token for removal.
    @discardableResult
    public func addAnalysisObserver(
        needsTimeDomain: Bool = true,
        _ handler: @escaping (AnalysisFrame) -> Void
    ) -> UUID {
        let token = UUID()
        analysisObservers[token] = (needsTimeDomain, handler)
        return token
    }

    public func removeAnalysisObserver(_ token: UUID) {
        analysisObservers.removeValue(forKey: token)
    }

    /// Registers an additional listener for `AVAudioEngineConfigurationChange`.
    public func addConfigurationChangeObserver(_ handler: @escaping () -> Void) {
        configurationObservers.append(handler)
    }

    /// Starts the underlying `AVAudioEngine` if it is not already running.
    public func startIfNeeded() throws {
        if !engine.isRunning {
            try engine.start()
        }
    }

    /// Stops the underlying `AVAudioEngine`.
    public func stopEngine() {
        if engine.isRunning {
            engine.stop()
        }
    }

    /// Reconnects `filePlayer` to `sourceMixer` using the audio file's native `processingFormat`.
    public func connectFilePlayer(format: AVAudioFormat) {
        let current = filePlayer.outputFormat(forBus: 0)
        guard current != format else { return }
        engine.disconnectNodeOutput(filePlayer)
        engine.connect(filePlayer, to: sourceMixer, format: format)
    }

    public var shouldIgnoreConfigurationRestart: Bool {
        ProcessInfo.processInfo.systemUptime < suppressConfigurationRestartUntil
    }

    /// Point the stream source at the station's sample rate so the ring is consumed
    /// at the same clock the decoder produces.
    public func adoptStreamSampleRate(_ sampleRate: Double) {
        guard sampleRate > 0 else { return }
        guard abs(streamRenderRate - sampleRate) > 1 else { return }
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: sampleRate,
            channels: streamFormat.channelCount
        ) else { return }

        suppressConfigurationRestartUntil = ProcessInfo.processInfo.systemUptime + 0.7
        let volume = streamMixer.outputVolume
        let pan = streamMixer.pan
        engine.disconnectNodeOutput(streamSource)
        engine.detach(streamSource)
        let source = makeStreamSource(format: format, ring: streamRing)
        streamSource = source
        streamRenderRate = sampleRate
        engine.attach(streamSource)
        engine.connect(streamSource, to: streamMixer, format: format)
        engine.disconnectNodeOutput(streamMixer)
        engine.connect(streamMixer, to: sourceMixer, format: format)
        streamMixer.outputVolume = volume
        streamMixer.pan = pan
    }

    /// Reconnects the stream source after an engine reset, at the rate its render block
    /// was built with. Forcing `streamFormat` (44.1 kHz) onto a 48 kHz block leaves the
    /// block pulling at 48 kHz while `outputFormat` reports 44.1 kHz, so the next station
    /// plays at the wrong speed.
    public func reconnectStreamPlayerIfNeeded() {
        guard let format = AVAudioFormat(
            standardFormatWithSampleRate: streamRenderRate,
            channels: streamFormat.channelCount
        ) else { return }
        let current = streamSource.outputFormat(forBus: 0)
        guard abs(current.sampleRate - format.sampleRate) > 1 || current.channelCount != format.channelCount else {
            return
        }
        engine.disconnectNodeOutput(streamSource)
        engine.disconnectNodeOutput(streamMixer)
        engine.connect(streamSource, to: streamMixer, format: format)
        engine.connect(streamMixer, to: sourceMixer, format: format)
    }

    /// Output volume in `0.0 ... 1.0`.
    public var volume: Float {
        get { engine.mainMixerNode.outputVolume }
        set { engine.mainMixerNode.outputVolume = min(1, max(0, newValue)) }
    }

    /// Stereo balance in `-1.0 ... 1.0`.
    public var balance: Float {
        get { filePlayer.pan }
        set {
            let clamped = min(1, max(-1, newValue))
            filePlayer.pan = clamped
            streamMixer.pan = clamped
        }
    }
}
