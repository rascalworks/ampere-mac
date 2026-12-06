import Foundation
import Testing
@testable import AmpereAudio

@Suite("Custom visualizers")
struct CustomVisualizerStoreTests {
    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ampere-presets-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Converts a MilkDrop .milk preset into Butterchurn JSON")
    func convertsMilkPreset() throws {
        let milk = """
        MILKDROP_PRESET_VERSION=201
        PSVERSION=2
        [preset00]
        fRating=4.000000
        fGammaAdj=1.500000
        fDecay=0.980000
        zoom=1.020000
        rot=0.010000
        wave_r=0.500000
        per_frame_init_1=my_phase = 0;
        per_frame_1=my_phase = my_phase + 0.05 * bass; // advance
        per_frame_2=wave_r = 0.5 + 0.5 * sin(time + my_phase);
        per_frame_3=zoom = if(above(bass, 1.2), 1.05, 1.01);
        per_pixel_1=rot = rot + 0.02 * rad;
        shapecode_0_enabled=1
        shapecode_0_sides=6
        shape_0_per_frame1=rad = 0.2 + 0.1 * bass;
        wavecode_0_enabled=1
        wavecode_0_samples=512
        wave_0_per_point1=x = sample; y = 0.5 + 0.2 * value1;
        """

        let dict = try MilkPresetConverter.convert(milkText: milk)
        let baseVals = try #require(dict["baseVals"] as? [String: Double])
        #expect(baseVals["rating"] == 4.0)
        #expect(baseVals["gammaadj"] == 1.5)
        #expect(baseVals["decay"] == 0.98)
        #expect(baseVals["zoom"] == 1.02)

        let initJS = try #require(dict["init_eqs_str"] as? String)
        let frameJS = try #require(dict["frame_eqs_str"] as? String)
        let pixelJS = try #require(dict["pixel_eqs_str"] as? String)

        #expect(initJS.contains("a.my_phase=0;"))
        #expect(frameJS.contains("Math.sin(a.time + a.my_phase)"))
        #expect(frameJS.contains("ifcond(above(a.bass, 1.2), 1.05, 1.01)"))
        #expect(!frameJS.contains("// advance"))
        #expect(pixelJS.contains("a.rot = a.rot + 0.02 * a.rad"))

        let shapes = try #require(dict["shapes"] as? [[String: Any]])
        #expect(shapes.count == 4)
        let shape0Base = try #require(shapes[0]["baseVals"] as? [String: Double])
        #expect(shape0Base["enabled"] == 1)
        #expect(shape0Base["sides"] == 6)

        let waves = try #require(dict["waves"] as? [[String: Any]])
        #expect(waves.count == 4)
        let wave0Point = try #require(waves[0]["point_eqs_str"] as? String)
        #expect(wave0Point.contains("a.x = a.sample"))
    }

    @Test("Imports, persists, reloads, and deletes a .milk file")
    func importAndDeleteMilkFile() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = dir.appendingPathComponent("Neon Pulse.milk")
        try "[preset00]\nzoom=1.03\nper_frame_1=rot=0.02*sin(time);\n".write(to: source, atomically: true, encoding: .utf8)

        let presetsDir = dir.appendingPathComponent("Presets", isDirectory: true)
        let imported = try CustomVisualizerStore.importFile(from: source, into: presetsDir)
        #expect(imported.count == 1)
        #expect(imported[0].name == "Neon Pulse")

        let reloaded = CustomVisualizerStore.loadAll(from: presetsDir)
        #expect(reloaded.count == 1)
        #expect(reloaded[0].name == "Neon Pulse")

        let combined = CustomVisualizerStore.combinedJSON(for: reloaded)
        #expect(combined.contains("Neon Pulse"))

        try CustomVisualizerStore.delete(reloaded[0])
        #expect(CustomVisualizerStore.loadAll(from: presetsDir).isEmpty)
    }

    @Test("Imports a multi-preset Butterchurn JSON pack")
    func importsJSONPack() throws {
        let dir = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let pack: [String: Any] = [
            "Alpha Wave": ["baseVals": ["zoom": 1.01]],
            "Beta Glow": ["baseVals": ["zoom": 1.04]]
        ]
        let source = dir.appendingPathComponent("pack.json")
        let data = try JSONSerialization.data(withJSONObject: pack)
        try data.write(to: source)

        let presetsDir = dir.appendingPathComponent("Presets", isDirectory: true)
        let imported = try CustomVisualizerStore.importFile(from: source, into: presetsDir)
        #expect(imported.map(\.name) == ["Alpha Wave", "Beta Glow"])
    }
}
