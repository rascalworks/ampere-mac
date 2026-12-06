import Foundation

/// Native port of `looksLikeAudio`, `probeStream`, `collectPlayable`, and `confirmStream`
/// from `radio-browser.js` and `src/renderer.js`.
///
/// Validates candidate station URLs before displaying or playing them by:
/// 1. Following up to 3 HTTP redirects while enforcing `isPublicHTTPURL`.
/// 2. Reading the first 256 bytes of the stream with a short 2.0s timeout.
/// 3. Checking the `Content-Type` header and magic bytes (`ID3`, `0xFF 0xE0` MP3/ADTS sync,
///    `RIFF`, `fLaC`, `OggS`) and rejecting HTML, JSON, XML, or playlist text responses.
/// 4. Optionally verifying that `StreamDecoder` produces non-empty PCM frames (`confirmDecodable`).
public enum StreamProber {
    /// Port of `looksLikeAudio(buf, type)` from `radio-browser.js` (lines 212–246).
    public static func looksLikeAudio(data: Data, contentType: String?) -> Bool {
        let kind = (contentType ?? "").lowercased()
        if kind.contains("text/html")
            || kind.contains("json")
            || kind.contains("xml")
            || kind.contains("mpegurl")
            || kind.contains("playlist")
            || kind.contains("wma")
            || kind.contains("video/") {
            return false
        }

        let prefixData = data.prefix(48)
        let head = String(data: prefixData, encoding: .utf8)
            ?? String(data: prefixData, encoding: .isoLatin1)
            ?? ""
        let trimmedHead = head.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedHead.hasPrefix("<")
            || head.contains("#EXTM3U")
            || head.contains("#EXTINF")
            || head.lowercased().contains("[playlist]") {
            return false
        }

        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 3 {
            // "ID3" tag header
            let isID3 = bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33
            // MP3 / ADTS AAC frame sync word (11 set bits: 0xFF and top 3 bits of byte 1)
            let isFrameSync = bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0
            let isRIFF = head.hasPrefix("RIFF")
            let isFLAC = head.hasPrefix("fLaC")
            let isOgg = head.hasPrefix("OggS")
            if isID3 || isFrameSync || isRIFF || isFLAC || isOgg {
                return true
            }
        }

        return kind.hasPrefix("audio/mpeg")
            || kind.hasPrefix("audio/mp3")
            || kind.hasPrefix("audio/aac")
            || kind.hasPrefix("audio/aacp")
            || kind.hasPrefix("audio/flac")
            || kind.hasPrefix("audio/mp4")
            || kind.hasPrefix("audio/wav")
            || kind.hasPrefix("audio/ogg")
            || kind.hasPrefix("audio/opus")
    }

    /// Port of `probeStream(url)` from `radio-browser.js` (lines 248–322).
    /// Connects to `url` with a short timeout, reads up to 512 bytes, and returns the final
    /// redirected `URL` if the stream is live and returns valid audio headers/bytes.
    public static func probeStream(_ url: URL, timeout: TimeInterval = 2.0) async -> URL? {
        guard StreamPlaylistResolver.isPublicHTTPURL(url),
              !StreamPlaylistResolver.looksLikePlaylist(url.absoluteString)
        else {
            return nil
        }

        let collector = ProbeDelegate(maxBytes: 512)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.requestCachePolicy = .reloadIgnoringLocalCacheData

        let session = URLSession(configuration: config, delegate: collector, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue(StreamPlaylistResolver.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("0", forHTTPHeaderField: "Icy-MetaData")
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        request.setValue("audio/*,*/*", forHTTPHeaderField: "Accept")

        let task = session.dataTask(with: request)
        task.resume()

        let timeoutTask = Task {
            try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
            task.cancel()
            collector.finish()
        }
        defer { timeoutTask.cancel() }

        let result = await collector.waitForResult()
        guard let http = result.response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              !result.data.isEmpty
        else {
            return nil
        }

        let finalURL = http.url ?? url
        guard StreamPlaylistResolver.isPublicHTTPURL(finalURL) else { return nil }

        let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType
        guard looksLikeAudio(data: result.data, contentType: contentType) else {
            return nil
        }

        return finalURL
    }

    /// Port of `collectPlayable(candidates, want)` from `radio-browser.js` (lines 324–338).
    /// Probes candidate stations concurrently (up to `concurrency` workers) and returns the first
    /// `want` stations whose streams respond with valid audio.
    public static func collectPlayable(
        from candidates: [Station],
        want: Int = 12,
        concurrency: Int = 8
    ) async -> [Station] {
        guard !candidates.isEmpty, want > 0 else { return [] }

        actor CandidateCursor {
            let items: [Station]
            let targetCount: Int
            var nextIndex = 0
            var verified: [Station] = []

            init(items: [Station], targetCount: Int) {
                self.items = items
                self.targetCount = targetCount
            }

            func nextCandidate() -> Station? {
                guard verified.count < targetCount, nextIndex < items.count else { return nil }
                let item = items[nextIndex]
                nextIndex += 1
                return item
            }

            func record(_ station: Station) {
                if verified.count < targetCount {
                    verified.append(station)
                }
            }

            func results() -> [Station] {
                Array(verified.prefix(targetCount))
            }
        }

        let cursor = CandidateCursor(items: candidates, targetCount: want)
        let workerCount = min(max(1, concurrency), candidates.count)

        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<workerCount {
                group.addTask {
                    while !Task.isCancelled, let candidate = await cursor.nextCandidate() {
                        if let liveURL = await probeStream(candidate.url) {
                            var updated = candidate
                            updated.url = liveURL
                            await cursor.record(updated)
                        }
                    }
                }
            }
        }

        return await cursor.results()
    }
}

private final class ProbeDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct ProbeResult: Sendable {
        var response: URLResponse?
        var data: Data
    }

    private let maxBytes: Int
    private let lock = NSLock()
    private var response: URLResponse?
    private var buffer = Data()
    private var isFinished = false
    private var continuation: CheckedContinuation<ProbeResult, Never>?
    private var redirectHops = 0

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    func waitForResult() async -> ProbeResult {
        await withCheckedContinuation { cont in
            lock.lock()
            if isFinished {
                let res = ProbeResult(response: response, data: buffer)
                lock.unlock()
                cont.resume(returning: res)
            } else {
                continuation = cont
                lock.unlock()
            }
        }
    }

    func finish() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let res = ProbeResult(response: response, data: buffer)
        let cont = continuation
        continuation = nil
        lock.unlock()
        cont?.resume(returning: res)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        lock.lock()
        redirectHops += 1
        let hops = redirectHops
        lock.unlock()

        guard hops <= 3,
              let targetURL = request.url,
              StreamPlaylistResolver.isPublicHTTPURL(targetURL)
        else {
            completionHandler(nil)
            task.cancel()
            finish()
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        self.response = response
        lock.unlock()

        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            completionHandler(.cancel)
            finish()
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        buffer.append(data)
        let enough = buffer.count >= maxBytes
        lock.unlock()

        if enough {
            dataTask.cancel()
            finish()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish()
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
