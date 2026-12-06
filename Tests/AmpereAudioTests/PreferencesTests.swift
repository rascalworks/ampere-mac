import Foundation
import Testing
@testable import AmpereAudio

@Suite("Preferences")
struct PreferencesTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-prefs-test-\(UUID().uuidString).json")
    }

    @Test("Reads an Electron-shaped prefs file, ignoring unknown keys")
    @MainActor
    func loadsElectronShapedFile() throws {
        let url = temporaryFileURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let json = """
        {
          "windowBounds": { "x": 100, "y": 200, "width": 800, "height": 740 },
          "radioVolume": 0.42,
          "radioTab": "recent",
          "radioSource": "somafm",
          "visualizerMode": "grid",
          "visualizerPreset": null,
          "compactMode": true,
          "userFavorites": [
            {
              "id": "a",
              "name": "Station A",
              "url": "https://example.com/a",
              "tags": ["dance"],
              "bitrate": 128,
              "codec": "MP3",
              "country": "NL",
              "countrycode": "NL",
              "source": "user-favorite"
            }
          ],
          "recentStations": [
            { "name": "No Id Station", "url": "https://example.com/b" }
          ],
          "someFutureKey": { "nested": true }
        }
        """
        try Data(json.utf8).write(to: url)

        let prefs = Preferences(fileURL: url)
        #expect(prefs.radioVolume == 0.42)
        #expect(prefs.radioTab == "recent")
        #expect(prefs.radioSource == "somafm")
        #expect(prefs.visualizerMode == "grid")
        #expect(prefs.visualizerPreset == nil)
        #expect(prefs.compactMode == true)
        #expect(prefs.windowBounds.width == 800)
        #expect(prefs.userFavorites.map(\.name) == ["Station A"])
        #expect(prefs.userFavorites.first?.source == "user-favorite")
        // A station missing most fields is still usable, deriving an id from its url.
        #expect(prefs.recentStations.count == 1)
        #expect(prefs.recentStations.first?.id == "https://example.com/b")
    }

    @Test("Saves changes and reads them back")
    @MainActor
    func roundTrips() throws {
        let url = temporaryFileURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let prefs = Preferences(fileURL: url)
        prefs.radioVolume = 0.33
        prefs.compactMode = true
        prefs.visualizerPreset = "Geiss - Artifact 01"
        prefs.userFavorites = [
            Station(id: "x", name: "X", url: URL(string: "https://example.com/x")!)
        ]
        prefs.saveNow()

        let reloaded = Preferences(fileURL: url)
        #expect(reloaded.radioVolume == 0.33)
        #expect(reloaded.compactMode == true)
        #expect(reloaded.visualizerPreset == "Geiss - Artifact 01")
        #expect(reloaded.userFavorites.map(\.name) == ["X"])
    }

    @Test("A malformed file falls back to defaults")
    @MainActor
    func malformedFileFallsBack() throws {
        let url = temporaryFileURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{ not json".utf8).write(to: url)

        let prefs = Preferences(fileURL: url)
        #expect(prefs.radioVolume == 0.85)
        #expect(prefs.userFavorites.isEmpty)
        #expect(prefs.visualizerMode == "milkdrop")
    }
}
