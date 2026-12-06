#if os(macOS)
import AmpereAudio
import AppKit
import SwiftUI
import WebKit

/// Unbuffered diagnostic channel for the embedded visualizer. Goes to stderr so
/// it survives redirection to a file (stdout is block-buffered there).
func ampereVizLog(_ text: String) {
    FileHandle.standardError.write(Data("[ampere-viz] \(text)\n".utf8))
}

/// Hosts the Butterchurn / MilkDrop engine inside a `WKWebView`, driven by the
/// native audio tap.
///
/// Only created when the app is running from a real bundle and the bundled
/// assets are present; otherwise the SwiftUI canvas visualizer is used instead.
/// It stays mounted while MilkDrop is the selected mode (to avoid a reload on
/// every play/pause) but only renders while audio is playing.
struct ButterchurnVisualizerView: NSViewRepresentable {
    let graph: AudioGraph
    let isPlaying: Bool
    let presetIndex: Int
    var customPresets: [CustomVisualizerPreset] = []
    /// Called once with the real preset names as soon as the engine is ready,
    /// and again whenever custom presets are added or removed.
    var onPresetNames: ([String]) -> Void

    static var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && assetsURL != nil
    }

    private static var assetsURL: URL? {
        // SwiftPM's `.process` flattens a resource directory's contents, so the
        // page may live at the bundle root rather than in a "Visualizer" folder.
        BundledResources.bundle.url(forResource: "visualizer", withExtension: "html", subdirectory: "Visualizer")
            ?? BundledResources.bundle.url(forResource: "visualizer", withExtension: "html")
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPresetNames: onPresetNames)
    }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.suppressesIncrementalRendering = false

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.setValue(false, forKey: "drawsBackground") // keep the canvas pure black
        webView.wantsLayer = true
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]

        configuration.userContentController.add(context.coordinator, name: "ampereLog")
        webView.navigationDelegate = context.coordinator

        context.coordinator.attach(
            webView: webView,
            graph: graph,
            isPlaying: isPlaying,
            customPresets: customPresets
        )

        if let url = Self.assetsURL {
            ampereVizLog("loading page: \(url.path)")
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            ampereVizLog("assets not found in bundle")
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.isPlaying = isPlaying
        context.coordinator.onPresetNames = onPresetNames
        context.coordinator.setCustomPresets(customPresets)
        context.coordinator.setPreset(presetIndex)
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.stop()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var webView: WKWebView?
        var graph: AudioGraph?
        var isPlaying: Bool = false
        var onPresetNames: ([String]) -> Void

        private var analysisToken: UUID?
        private var occlusionObserver: NSObjectProtocol?
        private var ready = false
        private var deliveredPresetNames = false
        private var desiredPresetIndex = 0
        private var loadedPresetIndex = -1
        private var desiredCustomPresets: [CustomVisualizerPreset] = []
        private var pushedCustomPresetsSignature: [String]?
        private var lastPlayingSent: Bool?
        /// Frames dropped while a push is still in flight. `evaluateJavaScript`
        /// round-trips through the web process, so queueing every frame would
        /// make the visualizer lag further and further behind the music.
        private var pushInFlight = false
        /// Reused packing buffer for the 3 x 1024 time-domain bytes. The base64
        /// string sent across the web-view bridge is the only per-push allocation.
        private var packedAudio = [UInt8](repeating: 0, count: SpectrumCapture.timeCount * 3)
        private var framesSinceReadyPoll = 0

        init(onPresetNames: @escaping ([String]) -> Void) {
            self.onPresetNames = onPresetNames
        }

        private var isSurfaceVisible: Bool {
            guard let webView, !webView.isHiddenOrHasHiddenAncestor else { return false }
            guard let window = webView.window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }

        func attach(
            webView: WKWebView,
            graph: AudioGraph,
            isPlaying: Bool,
            customPresets: [CustomVisualizerPreset]
        ) {
            self.webView = webView
            self.graph = graph
            self.isPlaying = isPlaying
            self.desiredCustomPresets = customPresets

            // One pump drives the deck meter, the menu bar and this host, so the
            // MilkDrop audio is always the frame the meters are showing.
            analysisToken = graph.addAnalysisObserver { [weak self] frame in
                MainActor.assumeIsolated { self?.handleFrame(frame) }
            }

            occlusionObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.syncPlayingState()
                }
            }
        }

        func stop() {
            if let occlusionObserver {
                NotificationCenter.default.removeObserver(occlusionObserver)
                self.occlusionObserver = nil
            }
            if let analysisToken, let graph {
                graph.removeAnalysisObserver(analysisToken)
            }
            analysisToken = nil
            webView = nil
        }

        private func syncPlayingState() {
            guard ready else { return }
            let active = isPlaying && isSurfaceVisible
            if lastPlayingSent != active {
                lastPlayingSent = active
                evaluate("window.ampereSetPlaying(\(active ? "true" : "false"));")
            }
        }

        func setCustomPresets(_ presets: [CustomVisualizerPreset]) {
            desiredCustomPresets = presets
            guard ready else { return }
            syncCustomPresetsIfNeeded()
        }

        private func syncCustomPresetsIfNeeded() {
            let signature = desiredCustomPresets.map { "\($0.name):\($0.json.count)" }
            guard pushedCustomPresetsSignature != signature else { return }
            pushedCustomPresetsSignature = signature

            let combined = CustomVisualizerStore.combinedJSON(for: desiredCustomPresets)
            let b64 = Data(combined.utf8).base64EncodedString()
            webView?.evaluateJavaScript("window.ampereSetCustomPresets(\"\(b64)\")") { [weak self] value, error in
                guard let self else { return }
                if let error {
                    ampereVizLog("setCustomPresets error: \(error.localizedDescription)")
                    return
                }
                if let json = value as? String,
                   let data = json.data(using: .utf8),
                   let names = try? JSONDecoder().decode([String].self, from: data),
                   !names.isEmpty {
                    self.deliveredPresetNames = true
                    self.onPresetNames(names)
                }
                self.loadedPresetIndex = -1
                self.setPreset(self.desiredPresetIndex)
            }
        }

        func setPreset(_ index: Int) {
            desiredPresetIndex = index
            guard ready, index != loadedPresetIndex else { return }
            loadedPresetIndex = index
            ampereVizLog("load preset \(index)")
            evaluate("window.ampereLoadPreset(\(index), 2.7);")
        }

        private func handleFrame(_ frame: AnalysisFrame) {
            guard let webView else { return }

            if !ready {
                // Butterchurn boots asynchronously once its scripts load, so poll
                // it (throttled) until it reports ready.
                framesSinceReadyPoll += 1
                guard framesSinceReadyPoll % 6 == 0 else { return }
                webView.evaluateJavaScript("!!window.__ampereVisualizerReady") { [weak self] value, error in
                    guard let self, !self.ready else { return }
                    if let error {
                        ampereVizLog("ready poll error: \(error.localizedDescription)")
                        return
                    }
                    guard (value as? Bool) == true else { return }
                    self.ready = true
                    ampereVizLog("visualizer reported ready")
                    self.loadedPresetIndex = -1
                    if self.desiredCustomPresets.isEmpty {
                        self.pushedCustomPresetsSignature = []
                        self.setPreset(self.desiredPresetIndex)
                        self.deliverPresetNames()
                    } else {
                        self.syncCustomPresetsIfNeeded()
                    }
                }
                return
            }

            if !deliveredPresetNames {
                deliverPresetNames()
            }

            let active = isPlaying && isSurfaceVisible
            if lastPlayingSent != active {
                lastPlayingSent = active
                evaluate("window.ampereSetPlaying(\(active ? "true" : "false"));")
            }

            guard active, frame.active, !pushInFlight else { return }
            pushInFlight = true
            let script = "window.amperePushAudio(\"\(encode(frame))\");"
            webView.evaluateJavaScript(script) { [weak self] _, _ in
                self?.pushInFlight = false
            }
        }

        private func deliverPresetNames() {
            webView?.evaluateJavaScript("window.amperePresetNamesJSON()") { [weak self] value, _ in
                guard let self, deliveredPresetNames == false else { return }
                guard let json = value as? String,
                      let data = json.data(using: .utf8),
                      let names = try? JSONDecoder().decode([String].self, from: data),
                      !names.isEmpty
                else { return }
                self.deliveredPresetNames = true
                self.onPresetNames(names)
            }
        }

        private func evaluate(_ script: String) {
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }

        // MARK: - Diagnostics

        nonisolated func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            MainActor.assumeIsolated {
                ampereVizLog("\(message.body)")
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            ampereVizLog("page finished loading")
        }

        nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            ampereVizLog("navigation failed: \(error.localizedDescription)")
        }

        nonisolated func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            ampereVizLog("provisional load failed: \(error.localizedDescription)")
        }

        /// Packs mono | left | right time-domain bytes (3 x 1024) as base64.
        private func encode(_ frame: AnalysisFrame) -> String {
            let count = SpectrumCapture.timeCount
            packedAudio.replaceSubrange(0..<count, with: frame.timeMono.prefix(count))
            packedAudio.replaceSubrange(count..<(count * 2), with: frame.timeLeft.prefix(count))
            packedAudio.replaceSubrange((count * 2)..<(count * 3), with: frame.timeRight.prefix(count))
            return Data(packedAudio).base64EncodedString()
        }
    }
}

/// Transparent input layer for the visualizer surface. SwiftUI has no
/// secondary-click gesture, so right-click (next preset) and double-click
/// (fullscreen) are handled here.
struct VisualizerClickOverlay: NSViewRepresentable {
    var onNextPreset: () -> Void
    var onToggleFullscreen: () -> Void

    func makeNSView(context: Context) -> ClickCatcherView {
        let view = ClickCatcherView()
        view.onNextPreset = onNextPreset
        view.onToggleFullscreen = onToggleFullscreen
        return view
    }

    func updateNSView(_ nsView: ClickCatcherView, context: Context) {
        nsView.onNextPreset = onNextPreset
        nsView.onToggleFullscreen = onToggleFullscreen
    }

    final class ClickCatcherView: NSView {
        var onNextPreset: (() -> Void)?
        var onToggleFullscreen: (() -> Void)?

        override func mouseDown(with event: NSEvent) {
            if event.clickCount >= 2 {
                onToggleFullscreen?()
            } else {
                super.mouseDown(with: event)
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            onNextPreset?()
        }
    }
}
#endif
