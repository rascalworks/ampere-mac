@preconcurrency import AVFoundation
import Foundation
import os

/// The app's bundle ID, read at run time. `releaseID` is only the fallback for runs
/// outside the app bundle (tests, `swift run`); it must equal `BUNDLE_ID` in
/// `release.conf`, which the build checks (`SOURCE_CHECKS`).
let releaseID = "dev.rascalworks.ampere"
let bundleID = Bundle.main.bundleIdentifier ?? releaseID

/// `log stream --predicate 'subsystem == "<bundle ID>" AND category == "radio"'`
let radioLog = Logger(subsystem: bundleID, category: "radio")

/// Events emitted by `StreamPipeline` back to `RadioController`.
public enum StreamEvent: Sendable, Equatable {
    case buffering
    case live
    case title(String)
}

/// Manages an active internet radio byte stream, ICY demuxing, packet decoding, and
/// pre-roll / low-water buffering into `AudioGraph.streamRing`.
public actor StreamPipeline {
    private nonisolated let ring: StreamRing
    private let format: AVAudioFormat

    /// Pre-roll threshold in seconds before starting playback. This is also the
    /// steady-state cushion: the ring is kept topped up to this level, so it is the
    /// most network jitter playback can ride out without a dropout.
    public let prerollSeconds: TimeInterval
    /// After an underrun, the ring waits for this much audio before playing again,
    /// so a stall is one clean pause instead of a burst of split-second dropouts.
    /// It defaults to the full pre-roll: a live stream arrives in real time, so the
    /// cushion playback resumes with is the cushion it keeps until the next stall.
    /// Resuming lower would leave every later hiccup with less to ride on.
    public let resumeSeconds: TimeInterval
    /// If the pre-roll is not full by the start watchdog but at least this much
    /// audio is decoded, playback starts with what is there instead of failing.
    /// This is the old 2 s pre-roll, so a slow station never starts thinner than before.
    private let minimumStartSeconds: TimeInterval = 2.0
    /// Queue depth below which the status reports buffering. Playback is not paused.
    public let lowWaterSeconds: TimeInterval
    /// Retained so callers can still name a cap. Audio is never dropped or withheld to meet it.
    public let highWaterSeconds: TimeInterval

    /// PCM is packed into blocks of this many frames before it is scheduled (~186 ms at 44.1 kHz).
    private let scheduleFrames: AVAudioFrameCount = 8192
    private var staging: AVAudioPCMBuffer?
    /// Full blocks decoded but not yet written. Keeps a fast station from piling
    /// tens of seconds into the ring, which pegs the meter and hides underruns.
    private var heldBlocks: [AVAudioPCMBuffer] = []
    private var hasStarted = false
    private var reportedLive = false
    /// Audio needed before the first start. Drops to `minimumStartSeconds` once the
    /// start watchdog fires on a slow station.
    private var startThreshold: TimeInterval
    /// True after the render thread ran dry, until `resumeSeconds` are queued again.
    private var rebuffering = false
    private var rebufferStartedAt: ContinuousClock.Instant?
    private var seenUnderruns = 0
    /// A low-water `.buffering` was sent and no `.live` has followed it yet.
    private var lowWaterReported = false
    /// Decoded audio beyond this is dropped (oldest first, logged). A connect burst
    /// of 10-15 s is normal and kept; this only stops a runaway from growing latency
    /// and memory without limit.
    private let maxPendingSeconds: TimeInterval = 45
    private var pipelineGeneration: Int = 0
    private var continuation: AsyncThrowingStream<StreamEvent, Error>.Continuation?

    private var activeIcy: IcyDemuxer?
    private var activeDecoder: StreamDecoder?
    private var activeStreamURL: URL?
    private let adoptSampleRate: @Sendable (Double) async -> Void
    private let currentRenderRate: @Sendable () async -> Double
    private var adoptedRate: Double
    private var adoptTask: Task<Void, Never>?

    public init(
        ring: StreamRing,
        format: AVAudioFormat,
        prerollSeconds: TimeInterval = 4.0,
        resumeSeconds: TimeInterval = 4.0,
        lowWaterSeconds: TimeInterval = 0.5,
        highWaterSeconds: TimeInterval = 10.0,
        adoptSampleRate: @escaping @Sendable (Double) async -> Void = { _ in },
        currentRenderRate: @escaping @Sendable () async -> Double = { 44_100 }
    ) {
        self.ring = ring
        self.format = format
        self.adoptSampleRate = adoptSampleRate
        self.currentRenderRate = currentRenderRate
        self.adoptedRate = format.sampleRate
        self.prerollSeconds = prerollSeconds
        self.resumeSeconds = min(resumeSeconds, prerollSeconds)
        self.startThreshold = prerollSeconds
        self.lowWaterSeconds = lowWaterSeconds
        self.highWaterSeconds = highWaterSeconds
    }

    /// Streams audio from `url` and yields `.buffering`, `.live`, and `.title(...)` events.
    /// Cancelling the consuming Task immediately aborts the request and stops `streamPlayer`.
    public func run(
        url: URL,
        codecHint: String = "",
        session: URLSession? = nil
    ) -> AsyncThrowingStream<StreamEvent, Error> {
        pipelineGeneration &+= 1
        let activeGen = pipelineGeneration

        return AsyncThrowingStream { cont in
            self.continuation = cont
            let pumpTask = Task {
                await self.pump(url: url, codecHint: codecHint, generation: activeGen)
            }
            cont.onTermination = { _ in
                pumpTask.cancel()
                Task { await self.stopInternal(generation: activeGen) }
            }
        }
    }

    public func stop() {
        pipelineGeneration &+= 1
        resetPlaybackQueue()
        activeDecoder = nil
        activeIcy = nil
        continuation?.finish()
        continuation = nil
    }

    private func stopInternal(generation: Int) {
        guard generation == pipelineGeneration else { return }
        resetPlaybackQueue()
        activeDecoder = nil
        activeIcy = nil
    }

    private func pump(url: URL, codecHint: String, generation: Int) async {
        resetPlaybackQueue()
        // The render block is still on the previous station's clock. Trust that,
        // not the pipeline's 44.1 kHz format, or a 44.1 kHz station never retunes.
        adoptedRate = await currentRenderRate()
        guard generation == pipelineGeneration else { return }
        activeDecoder = nil
        activeIcy = nil

        guard StreamPlaylistResolver.isPublicHTTPURL(url) else {
            continuation?.finish(throwing: URLError(.badURL))
            return
        }

        let delegate = ChunkStreamDelegate(
            onResponse: { [weak self] response in
                await self?.handleResponse(response, url: url, codecHint: codecHint, generation: generation)
            },
            onData: { [weak self] data in
                await self?.handleDataChunk(data, generation: generation)
            },
            onComplete: { [weak self] error in
                await self?.handleComplete(error: error, generation: generation)
            }
        )

        // Create a dedicated session with the delegate set at initialization so
        // URLSessionDataDelegate callbacks (`didReceive response`, `didReceive data`) are
        // guaranteed to fire across all macOS/iOS versions.
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let streamSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { streamSession.invalidateAndCancel() }

        var request = URLRequest(url: url)
        request.setValue(StreamPlaylistResolver.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("1", forHTTPHeaderField: "Icy-MetaData")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 12

        continuation?.yield(.buffering)

        let task = streamSession.dataTask(with: request)
        task.resume()

        // Port of `START_BUFFER_MS` (attemptPlay in renderer.js): if the server connects
        // but fails to produce playable audio within 4.5s, abort this attempt so RadioController
        // can retry or offer "Failed — try next?".
        let startWatchdog = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(4500))
            guard !Task.isCancelled else { return }
            await self?.checkStartBufferWatchdog(generation: generation, task: task, delegate: delegate)
        }
        // AAC often arrives in bursts. Held audio has to move into the ring between
        // bursts, or the pre-roll cushion drains and the pill empties.
        let topUp = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                await self?.feedPlayer(generation: generation)
            }
        }
        defer {
            startWatchdog.cancel()
            topUp.cancel()
        }

        await withTaskCancellationHandler {
            await delegate.waitForCompletion()
        } onCancel: {
            task.cancel()
            streamSession.invalidateAndCancel()
            delegate.finish()
        }
    }

    private func checkStartBufferWatchdog(
        generation: Int,
        task: URLSessionDataTask,
        delegate: ChunkStreamDelegate
    ) {
        guard generation == pipelineGeneration, !hasStarted else { return }
        // The station is producing audio, just slower than the pre-roll. Start with
        // what is decoded rather than failing; the underrun path rebuffers if needed.
        let pending = pendingSeconds()
        if pending >= minimumStartSeconds {
            let preroll = prerollSeconds
            radioLog.notice("start watchdog: starting with \(pending, format: .fixed(precision: 2))s of a \(preroll, format: .fixed(precision: 1))s pre-roll")
            startThreshold = minimumStartSeconds
            feedPlayer(generation: generation)
            return
        }
        task.cancel()
        continuation?.finish(throwing: URLError(.timedOut))
        delegate.finish()
    }

    private func handleResponse(_ response: URLResponse, url: URL, codecHint: String, generation: Int) {
        guard generation == pipelineGeneration else { return }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            continuation?.finish(throwing: URLError(.badServerResponse))
            return
        }

        let contentType = (http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? "").lowercased()
        // If the URL returned a PLS/M3U playlist in the response body (e.g. station URL without .pls/.m3u extension),
        // we mark it so handleDataChunk can resolve it.
        let metaintHeader = http.value(forHTTPHeaderField: "icy-metaint") ?? ""
        activeIcy = IcyDemuxer(metaint: Int(metaintHeader.trimmingCharacters(in: .whitespaces)) ?? 0)
        activeStreamURL = url

        let hint = StreamDecoder.fileTypeHint(
            mimeType: contentType.isEmpty ? codecHint : contentType,
            url: url
        )
        activeDecoder = try? StreamDecoder(typeHint: hint, outputFormat: format) { [weak self] pcm in
            guard let self else { return }
            self.assumeIsolated { isolatedSelf in
                isolatedSelf.enqueue(pcm, generation: generation)
            }
        }
    }

    private func handleDataChunk(_ chunk: Data, generation: Int) {
        guard generation == pipelineGeneration, !chunk.isEmpty else { return }
        guard var icy = activeIcy, let decoder = activeDecoder else { return }

        let audioBytes = icy.feed(chunk) { [continuation] title in
            continuation?.yield(.title(title))
        }
        activeIcy = icy
        decoder.feed(audioBytes)
    }

    private func handleComplete(error: Error?, generation: Int) {
        guard generation == pipelineGeneration else { return }
        resetPlaybackQueue()
        continuation?.finish(throwing: error ?? URLError(.networkConnectionLost))
    }

    private func resetPlaybackQueue() {
        ring.stopAndClear()
        ring.sampleRate = format.sampleRate
        staging = nil
        heldBlocks.removeAll()
        hasStarted = false
        reportedLive = false
        startThreshold = prerollSeconds
        rebuffering = false
        rebufferStartedAt = nil
        seenUnderruns = ring.underrunCount
        lowWaterReported = false
        adoptTask?.cancel()
        adoptTask = nil
    }

    /// Copies decoded samples into fixed blocks and schedules those blocks immediately.
    /// Nothing is held back waiting for a playback callback. A late callback was starving
    /// the player (a gap) and then dumping the held audio (a stutter).
    private func enqueue(_ pcm: AVAudioPCMBuffer, generation: Int) {
        guard generation == pipelineGeneration else { return }
        guard pcm.frameLength > 0, let src = pcm.floatChannelData else { return }
        let channels = Int(pcm.format.channelCount)
        guard channels > 0 else { return }

        if abs(pcm.format.sampleRate - ring.sampleRate) > 1 {
            ring.sampleRate = pcm.format.sampleRate
        }
        if let staging, abs(staging.format.sampleRate - pcm.format.sampleRate) > 1 || staging.format.channelCount != pcm.format.channelCount {
            if staging.frameLength > 0 {
                heldBlocks.append(staging)
            }
            self.staging = nil
        }

        var offset: AVAudioFrameCount = 0
        while offset < pcm.frameLength {
            let block = stagingBuffer(matching: pcm.format)
            guard let dst = block.floatChannelData else { return }
            let count = min(block.frameCapacity - block.frameLength, pcm.frameLength - offset)
            let copyChannels = min(channels, Int(block.format.channelCount))
            for channel in 0..<copyChannels {
                dst[channel].advanced(by: Int(block.frameLength))
                    .update(from: src[channel].advanced(by: Int(offset)), count: Int(count))
            }
            block.frameLength += count
            offset += count
            if block.frameLength == block.frameCapacity {
                heldBlocks.append(block)
                staging = nil
            }
        }
        trimRunawayBacklog()
        feedPlayer(generation: generation)
    }

    /// Drops the oldest held blocks if decoded audio piles up far past any sane
    /// connect burst. Logged, because it is an audible skip.
    private func trimRunawayBacklog() {
        guard hasStarted, pendingSeconds() > maxPendingSeconds else { return }
        var dropped: TimeInterval = 0
        while pendingSeconds() > maxPendingSeconds - 5, let first = heldBlocks.first {
            heldBlocks.removeFirst()
            dropped += Double(first.frameLength) / max(first.format.sampleRate, 1)
        }
        let limit = maxPendingSeconds
        radioLog.error("backlog over \(limit, format: .fixed(precision: 0))s, dropped \(dropped, format: .fixed(precision: 1))s of the oldest decoded audio")
    }

    private func stagingBuffer(matching pcmFormat: AVAudioFormat) -> AVAudioPCMBuffer {
        if let staging { return staging }
        let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: scheduleFrames)!
        buffer.frameLength = 0
        staging = buffer
        return buffer
    }

    /// Writes a block into the ring. The ring holds ~11 s and is only topped up to the
    /// pre-roll, so a block always fits; a short write is logged rather than silent.
    private func schedule(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let wanted = Int(buffer.frameLength)
        let written = ring.write(buffer)
        if written < wanted {
            let lost = wanted - written
            radioLog.error("ring full: \(lost) frames did not fit and were dropped")
        }
    }

    /// Seconds of decoded audio still waiting to play (ring, held blocks and the partial
    /// block). `capacity` is the pre-roll target, which is the full mark on the meter.
    public func bufferLevel() -> (queued: TimeInterval, capacity: TimeInterval) {
        (pendingSeconds(), max(prerollSeconds, 0.001))
    }

    /// Decoded audio not yet played: the ring, full blocks held back, and the partial block.
    private func pendingSeconds() -> TimeInterval {
        var total = ring.queuedSeconds
        for block in heldBlocks where block.format.sampleRate > 0 {
            total += Double(block.frameLength) / block.format.sampleRate
        }
        if let staging, staging.format.sampleRate > 0 {
            total += Double(staging.frameLength) / staging.format.sampleRate
        }
        return total
    }

    private func feedPlayer(generation: Int) {
        guard generation == pipelineGeneration else { return }
        let queued = { self.ring.queuedSeconds }

        if !hasStarted {
            while let next = heldBlocks.first, queued() < prerollSeconds {
                heldBlocks.removeFirst()
                schedule(next)
            }
            if queued() < startThreshold,
               let partial = staging, partial.format.sampleRate > 0,
               queued() + Double(partial.frameLength) / partial.format.sampleRate >= startThreshold {
                schedule(partial)
                staging = nil
            }
            guard queued() >= startThreshold else { return }
            if abs(ring.sampleRate - adoptedRate) > 1 {
                scheduleRateAdopt(generation: generation)
                return
            }
            beginPlayback()
            return
        }

        if abs(ring.sampleRate - adoptedRate) > 1 {
            scheduleRateAdopt(generation: generation)
        }

        while let next = heldBlocks.first, queued() < prerollSeconds {
            heldBlocks.removeFirst()
            schedule(next)
        }

        if queued() < 1.0, let partial = staging, partial.frameLength > 0 {
            schedule(partial)
            staging = nil
        }

        let underruns = ring.underrunCount
        if underruns != seenUnderruns {
            seenUnderruns = underruns
            if !rebuffering {
                rebuffering = true
                rebufferStartedAt = .now
                reportedLive = false
                let resume = resumeSeconds
                let queuedNow = queued()
                let held = heldBlocks.count
                radioLog.notice("underrun #\(underruns): ring ran dry, rebuffering to \(resume, format: .fixed(precision: 1))s (queued \(queuedNow, format: .fixed(precision: 2))s, held blocks \(held))")
                continuation?.yield(.buffering)
            }
        }

        if rebuffering {
            guard queued() >= resumeSeconds, abs(ring.sampleRate - adoptedRate) <= 1 else { return }
            rebuffering = false
            if let started = rebufferStartedAt {
                let pause = String(describing: ContinuousClock.now - started)
                let queuedNow = queued()
                radioLog.notice("resumed after \(pause, privacy: .public) with \(queuedNow, format: .fixed(precision: 2))s queued")
            }
            rebufferStartedAt = nil
            beginPlayback()
            return
        }

        if queued() < lowWaterSeconds && heldBlocks.isEmpty {
            if !lowWaterReported {
                lowWaterReported = true
                continuation?.yield(.buffering)
            }
        } else if lowWaterReported, queued() >= lowWaterSeconds * 2 {
            // The dip recovered without running dry. Put the pill back to Live.
            lowWaterReported = false
            continuation?.yield(.live)
        }
    }

    /// Switches the audio node to the station rate before the ring starts draining.
    private func scheduleRateAdopt(generation: Int) {
        guard adoptTask == nil else { return }
        let rate = ring.sampleRate
        adoptTask = Task { [weak self] in
            await self?.performRateAdopt(rate, generation: generation)
        }
    }

    private func performRateAdopt(_ rate: Double, generation: Int) async {
        guard generation == pipelineGeneration else {
            adoptTask = nil
            return
        }
        await adoptSampleRate(rate)
        guard generation == pipelineGeneration else {
            adoptTask = nil
            return
        }
        adoptTask = nil
        adoptedRate = rate
        feedPlayer(generation: generation)
    }

    private func beginPlayback() {
        hasStarted = true
        lowWaterReported = false
        ring.startPlayback()
        if !reportedLive {
            reportedLive = true
            continuation?.yield(.live)
        }
    }
}

/// Serializes `URLSessionDataDelegate` callbacks so chunks are delivered strictly in order
/// and never reordered by concurrent `Task` scheduling.
private final class ChunkStreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let onResponse: @Sendable (URLResponse) async -> Void
    private let onData: @Sendable (Data) async -> Void
    private let onComplete: @Sendable (Error?) async -> Void
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var isFinished = false

    private let eventStream: AsyncStream<DelegateEvent>
    private let eventContinuation: AsyncStream<DelegateEvent>.Continuation
    private var workerTask: Task<Void, Never>?

    private enum DelegateEvent: Sendable {
        case response(URLResponse)
        case data(Data)
        case complete(Error?)
    }

    init(
        onResponse: @escaping @Sendable (URLResponse) async -> Void,
        onData: @escaping @Sendable (Data) async -> Void,
        onComplete: @escaping @Sendable (Error?) async -> Void
    ) {
        self.onResponse = onResponse
        self.onData = onData
        self.onComplete = onComplete

        var cont: AsyncStream<DelegateEvent>.Continuation!
        self.eventStream = AsyncStream { cont = $0 }
        self.eventContinuation = cont
        super.init()

        self.workerTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.eventStream {
                switch event {
                case .response(let res):
                    await self.onResponse(res)
                case .data(let chunk):
                    await self.onData(chunk)
                case .complete(let err):
                    await self.onComplete(err)
                    self.finish()
                    return
                }
            }
        }
    }

    func waitForCompletion() async {
        if isFinished { return }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if isFinished {
                cont.resume()
            } else {
                finishContinuation = cont
            }
        }
    }

    func finish() {
        guard !isFinished else { return }
        isFinished = true
        eventContinuation.finish()
        workerTask?.cancel()
        finishContinuation?.resume()
        finishContinuation = nil
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        completionHandler(.allow)
        eventContinuation.yield(.response(response))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        eventContinuation.yield(.data(data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        eventContinuation.yield(.complete(error))
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let serverTrust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
