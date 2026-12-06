import Foundation
import Testing
@testable import AmpereAudio

@Suite("Widget face")
struct WidgetFaceStoreTests {
    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-widget-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Round-trips the player face")
    func savesAndLoadsFace() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var face = WidgetFace.idle
        face.title = "Heart North West 105.4"
        face.subtitle = "Ace Of Base - All That She Wants"
        face.modeLabel = "Live"
        face.statusLeft = "Live"
        face.statusRight = "Stream"
        face.isPlaying = true
        face.volume = 0.62
        face.bars = (0..<WidgetFaceStore.barCount).map { Float($0) / Float(WidgetFaceStore.barCount) }
        face.updatedAt = Date(timeIntervalSince1970: 1_700_000_000)

        try WidgetFaceStore.save(face, to: directory)
        let loaded = WidgetFaceStore.load(from: directory)
        #expect(loaded == face)
    }

    @Test("Missing face reads as idle")
    func missingFaceIsIdle() {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(WidgetFaceStore.load(from: directory) == .idle)
    }

    @Test("Control queue keeps order")
    func commandQueueIsFIFO() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        try WidgetFaceStore.post(.next, to: directory)
        try WidgetFaceStore.post(.volumeUp, to: directory)
        #expect(WidgetFaceStore.takeCommand(from: directory) == .next)
        #expect(WidgetFaceStore.takeCommand(from: directory) == .volumeUp)
        #expect(WidgetFaceStore.takeCommand(from: directory) == nil)
    }
}
