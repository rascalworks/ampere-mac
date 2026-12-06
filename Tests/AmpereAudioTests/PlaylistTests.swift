import Foundation
import Testing
@testable import AmpereAudio

@Suite("Playlists")
struct PlaylistTests {
    private func temporaryFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-playlist-test-\(UUID().uuidString).json")
    }

    @Test("Saves and reloads a playlist in the ampere-playlist v1 shape")
    func roundTrips() throws {
        let url = temporaryFileURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let tracks = [
            Track(url: URL(fileURLWithPath: "/tmp/one.mp3"), title: "One", artist: "Artist"),
            Track(url: URL(fileURLWithPath: "/tmp/two.flac"), title: "Two", artist: "Other")
        ]
        try PlaylistStore.save(tracks: tracks, radio: nil, to: url, name: "My Mix")

        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(raw?["format"] as? String == "ampere-playlist")
        #expect(raw?["version"] as? Int == 1)
        #expect(raw?["name"] as? String == "My Mix")

        let document = try PlaylistStore.load(from: url)
        #expect(document.format == "ampere-playlist")
        #expect(document.version == 1)
        #expect(document.tracks.count == 2)
        #expect(document.tracks.compactMap(\.track).map(\.title) == ["One", "Two"])
    }

    @Test("Reads an Electron-authored playlist, dropping unusable entries")
    func readsElectronPlaylist() throws {
        let url = temporaryFileURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let json = """
        {
          "format": "ampere-playlist",
          "version": 1,
          "name": "saved",
          "savedAt": "2026-10-18T15:00:00.000Z",
          "tracks": [
            {
              "url": "file:///Users/peter/Music/a.mp3",
              "defaultName": "A Song",
              "metaData": { "title": "A Song", "artist": "Someone" }
            },
            { "metaData": { "title": "No URL" } },
            {
              "fileUrl": "file:///Users/peter/Music/b.m4a",
              "metaData": { "artist": "Only Artist" }
            }
          ],
          "radio": null
        }
        """
        try Data(json.utf8).write(to: url)

        let document = try PlaylistStore.load(from: url)
        #expect(document.tracks.count == 3)

        let tracks = document.tracks.compactMap(\.track)
        // The entry with no url/fileUrl is dropped; the rest survive.
        #expect(tracks.count == 2)
        #expect(tracks[0].title == "A Song")
        #expect(tracks[0].artist == "Someone")
        #expect(tracks[1].url.lastPathComponent == "b.m4a")
        #expect(tracks[1].title == "b")
    }

    @Test("Sanitises suggested playlist names")
    func sanitisesNames() {
        #expect(PlaylistStore.sanitize("My/Mix: 2026?") == "MyMix 2026")
        #expect(PlaylistStore.sanitize("") == "playlist")
        #expect(PlaylistStore.sanitize("///") == "playlist")
        #expect(PlaylistStore.sanitize("Driving Tunes").hasPrefix("Driving Tunes"))
    }
}
