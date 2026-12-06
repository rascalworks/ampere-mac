import Foundation

/// A user-imported Butterchurn / MilkDrop visualizer preset persisted on disk.
public struct CustomVisualizerPreset: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let fileURL: URL
    /// Serialized Butterchurn JSON object (`{"baseVals": ...}`).
    public let json: String

    public init(name: String, fileURL: URL, json: String) {
        self.id = name
        self.name = name
        self.fileURL = fileURL
        self.json = json
    }
}

public enum CustomVisualizerError: LocalizedError, Sendable {
    case unsupportedExtension(String)
    case unreadableFile
    case invalidJSON
    case emptyMilkFile

    public var errorDescription: String? {
        switch self {
        case .unsupportedExtension(let ext):
            return "Unsupported visualizer format “.\(ext)”. Choose a .milk or .json file."
        case .unreadableFile:
            return "Could not read the selected visualizer file."
        case .invalidJSON:
            return "The JSON file is not a valid Butterchurn preset."
        case .emptyMilkFile:
            return "The .milk file did not contain any preset data."
        }
    }
}

/// Manages user-imported `.milk` and Butterchurn `.json` visualizer presets in
/// `~/Library/Application Support/Ampere/Presets/`.
public enum CustomVisualizerStore {
    public static let supportedExtensions: Set<String> = ["milk", "json"]

    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("Ampere", isDirectory: true)
            .appendingPathComponent("Presets", isDirectory: true)
    }

    public static func isSupported(url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// Loads all persisted custom presets from `directory`, sorted alphabetically by name.
    public static func loadAll(from directory: URL = directory) -> [CustomVisualizerPreset] {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var loaded: [CustomVisualizerPreset] = []
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard let data = try? Data(contentsOf: url),
                  let text = String(data: data, encoding: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["baseVals"] is [String: Any]
            else {
                continue
            }
            let name = url.deletingPathExtension().lastPathComponent
            loaded.append(CustomVisualizerPreset(name: name, fileURL: url, json: text))
        }
        return loaded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Imports a `.milk` or Butterchurn `.json` file into `directory` and returns the
    /// newly saved preset(s).
    @discardableResult
    public static func importFile(
        from sourceURL: URL,
        into directory: URL = directory
    ) throws -> [CustomVisualizerPreset] {
        let ext = sourceURL.pathExtension.lowercased()
        guard supportedExtensions.contains(ext) else {
            throw CustomVisualizerError.unsupportedExtension(ext)
        }

        guard let data = try? Data(contentsOf: sourceURL) else {
            throw CustomVisualizerError.unreadableFile
        }

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let baseName = sanitizeName(sourceURL.deletingPathExtension().lastPathComponent)
        var imported: [CustomVisualizerPreset] = []

        if ext == "milk" {
            let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1)
                ?? ""
            let presetObject = try MilkPresetConverter.convert(milkText: text)
            let jsonData = try JSONSerialization.data(withJSONObject: presetObject, options: [.sortedKeys])
            guard let jsonString = String(data: jsonData, encoding: .utf8) else {
                throw CustomVisualizerError.invalidJSON
            }
            let dest = uniqueFileURL(named: baseName, in: directory)
            try jsonData.write(to: dest, options: .atomic)
            imported.append(CustomVisualizerPreset(
                name: dest.deletingPathExtension().lastPathComponent,
                fileURL: dest,
                json: jsonString
            ))
        } else {
            guard let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CustomVisualizerError.invalidJSON
            }
            if rawObj["baseVals"] is [String: Any] {
                let normalized = normalizePresetJSON(rawObj)
                let jsonData = try JSONSerialization.data(withJSONObject: normalized, options: [.sortedKeys])
                guard let jsonString = String(data: jsonData, encoding: .utf8) else {
                    throw CustomVisualizerError.invalidJSON
                }
                let dest = uniqueFileURL(named: baseName, in: directory)
                try jsonData.write(to: dest, options: .atomic)
                imported.append(CustomVisualizerPreset(
                    name: dest.deletingPathExtension().lastPathComponent,
                    fileURL: dest,
                    json: jsonString
                ))
            } else {
                // Multi-preset pack: `{ "Preset A": { "baseVals": ... }, ... }`
                for (key, value) in rawObj.sorted(by: { $0.key < $1.key }) {
                    guard let presetDict = value as? [String: Any], presetDict["baseVals"] is [String: Any] else {
                        continue
                    }
                    let normalized = normalizePresetJSON(presetDict)
                    let jsonData = try JSONSerialization.data(withJSONObject: normalized, options: [.sortedKeys])
                    guard let jsonString = String(data: jsonData, encoding: .utf8) else { continue }
                    let dest = uniqueFileURL(named: sanitizeName(key), in: directory)
                    try jsonData.write(to: dest, options: .atomic)
                    imported.append(CustomVisualizerPreset(
                        name: dest.deletingPathExtension().lastPathComponent,
                        fileURL: dest,
                        json: jsonString
                    ))
                }
                if imported.isEmpty {
                    throw CustomVisualizerError.invalidJSON
                }
            }
        }

        return imported
    }

    /// Removes a persisted custom preset from disk.
    public static func delete(_ preset: CustomVisualizerPreset) throws {
        if FileManager.default.fileExists(atPath: preset.fileURL.path) {
            try FileManager.default.removeItem(at: preset.fileURL)
        }
    }

    /// Encodes all custom presets into a single JSON dictionary `{ name: presetObject }`
    /// ready to hand to `window.ampereSetCustomPresets(...)`.
    public static func combinedJSON(for presets: [CustomVisualizerPreset]) -> String {
        var map: [String: Any] = [:]
        for preset in presets {
            if let data = preset.json.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                map[preset.name] = obj
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: map, options: []),
              let text = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return text
    }

    // MARK: - Helpers

    private static func normalizePresetJSON(_ dict: [String: Any]) -> [String: Any] {
        var out = dict
        if out["init_eqs_str"] == nil { out["init_eqs_str"] = "" }
        if out["frame_eqs_str"] == nil { out["frame_eqs_str"] = "" }
        if out["pixel_eqs_str"] == nil { out["pixel_eqs_str"] = "" }
        if out["warp"] == nil { out["warp"] = "" }
        if out["comp"] == nil { out["comp"] = "" }
        if out["shapes"] == nil {
            out["shapes"] = (0..<4).map { _ in ["baseVals": ["enabled": 0]] }
        }
        if out["waves"] == nil {
            out["waves"] = (0..<4).map { _ in ["baseVals": ["enabled": 0]] }
        }
        return out
    }

    private static func sanitizeName(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Custom Visualizer" : cleaned
    }

    private static func uniqueFileURL(named baseName: String, in directory: URL) -> URL {
        var candidate = directory.appendingPathComponent("\(baseName).json")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName) (\(suffix)).json")
            suffix += 1
        }
        return candidate
    }
}

// MARK: - MilkDrop (.milk) -> Butterchurn JSON Converter

/// Converts raw MilkDrop `.milk` preset files into Butterchurn-compatible JSON
/// preset dictionaries (parameters, 4 custom shapes, 4 custom waves, and EEL2
/// init / per-frame / per-pixel / per-point equations compiled to JS).
public enum MilkPresetConverter {
    /// Maps MilkDrop `.milk` top-level parameter keys to Butterchurn `baseVals` keys.
    private static let baseKeyMap: [String: String] = [
        "fRating": "rating",
        "fGammaAdj": "gammaadj",
        "fDecay": "decay",
        "fVideoEchoZoom": "echo_zoom",
        "fVideoEchoAlpha": "echo_alpha",
        "nVideoEchoOrientation": "echo_orient",
        "nWaveMode": "wave_mode",
        "bAdditiveWaves": "additivewave",
        "bWaveDots": "wave_dots",
        "bWaveThick": "wave_thick",
        "bModWaveAlphaByVolume": "modwavealphabyvolume",
        "bMaximizeWaveColor": "wave_brighten",
        "bTexWrap": "wrap",
        "bDarkenCenter": "darken_center",
        "bRedBlueStereo": "red_blue",
        "bBrighten": "brighten",
        "bDarken": "darken",
        "bSolarize": "solarize",
        "bInvert": "invert",
        "fWaveAlpha": "wave_a",
        "fWaveScale": "wave_scale",
        "fWaveSmoothing": "wave_smoothing",
        "fWaveParam": "wave_mystery",
        "fModWaveAlphaStart": "modwavealphastart",
        "fModWaveAlphaEnd": "modwavealphaend",
        "fWarpAnimSpeed": "warpanimspeed",
        "fWarpScale": "warpscale",
        "fZoomExponent": "zoomexp",
        "fShader": "fshader",
        "zoom": "zoom",
        "rot": "rot",
        "cx": "cx",
        "cy": "cy",
        "dx": "dx",
        "dy": "dy",
        "warp": "warp",
        "sx": "sx",
        "sy": "sy",
        "wave_r": "wave_r",
        "wave_g": "wave_g",
        "wave_b": "wave_b",
        "wave_x": "wave_x",
        "wave_y": "wave_y",
        "ob_size": "ob_size",
        "ob_r": "ob_r",
        "ob_g": "ob_g",
        "ob_b": "ob_b",
        "ob_a": "ob_a",
        "ib_size": "ib_size",
        "ib_r": "ib_r",
        "ib_g": "ib_g",
        "ib_b": "ib_b",
        "ib_a": "ib_a",
        "nMotionVectorsX": "mv_x",
        "nMotionVectorsY": "mv_y",
        "mv_dx": "mv_dx",
        "mv_dy": "mv_dy",
        "mv_l": "mv_l",
        "mv_r": "mv_r",
        "mv_g": "mv_g",
        "mv_b": "mv_b",
        "mv_a": "mv_a",
        "b1n": "b1n",
        "b2n": "b2n",
        "b3n": "b3n",
        "b1x": "b1x",
        "b2x": "b2x",
        "b3x": "b3x",
        "b1ed": "b1ed"
    ]

    /// Built-in MilkDrop EEL variables supplied by Butterchurn at runtime
    /// (must not be zero-initialized in `init_eqs_str`).
    private static let builtinVars: Set<String> = [
        "time", "fps", "frame", "progress", "bass", "mid", "treb",
        "bass_att", "mid_att", "treb_att", "meshx", "meshy", "pixelsx", "pixelsy",
        "aspectx", "aspecty", "rad", "ang", "x", "y", "sample", "value1", "value2",
        "zoom", "zoomexp", "rot", "warp", "cx", "cy", "dx", "dy", "sx", "sy",
        "wave_r", "wave_g", "wave_b", "wave_a", "wave_x", "wave_y", "wave_mode",
        "wave_mystery", "wave_usedots", "wave_thick", "wave_additive", "wave_brighten",
        "ob_size", "ob_r", "ob_g", "ob_b", "ob_a",
        "ib_size", "ib_r", "ib_g", "ib_b", "ib_a",
        "mv_x", "mv_y", "mv_dx", "mv_dy", "mv_l", "mv_r", "mv_g", "mv_b", "mv_a",
        "decay", "gamma", "echo_zoom", "echo_alpha", "echo_orient",
        "darken_center", "wrap", "invert", "brighten", "darken", "solarize",
        "monitor", "r", "g", "b", "a", "r2", "g2", "b2", "a2",
        "border_r", "border_g", "border_b", "border_a",
        "sides", "textured", "additive", "thick", "instance", "num_inst",
        "tex_ang", "tex_zoom", "scaling", "smoothing", "spectrum", "usedots", "samples",
        "q1", "q2", "q3", "q4", "q5", "q6", "q7", "q8",
        "q9", "q10", "q11", "q12", "q13", "q14", "q15", "q16",
        "q17", "q18", "q19", "q20", "q21", "q22", "q23", "q24",
        "q25", "q26", "q27", "q28", "q29", "q30", "q31", "q32",
        "t1", "t2", "t3", "t4", "t5", "t6", "t7", "t8",
        "reg00", "reg01", "reg02", "reg03", "reg04", "reg05", "reg06", "reg07",
        "reg08", "reg09", "reg10", "reg11", "reg12", "reg13", "reg14", "reg15",
        "reg16", "reg17", "reg18", "reg19", "reg20", "reg21", "reg22", "reg23",
        "reg24", "reg25", "reg26", "reg27", "reg28", "reg29", "reg30", "reg31",
        "gmegabuf", "megabuf"
    ]

    /// Math.* mappings from MilkDrop EEL2 functions to JavaScript.
    private static let mathFunctions: [String: String] = [
        "sin": "Math.sin",
        "cos": "Math.cos",
        "tan": "Math.tan",
        "asin": "Math.asin",
        "acos": "Math.acos",
        "atan": "Math.atan",
        "atan2": "Math.atan2",
        "exp": "Math.exp",
        "log": "Math.log",
        "sqrt": "Math.sqrt",
        "abs": "Math.abs",
        "min": "Math.min",
        "max": "Math.max",
        "floor": "Math.floor",
        "ceil": "Math.ceil",
        "int": "Math.floor"
    ]

    /// Butterchurn global EEL helper functions defined on `window`.
    private static let butterchurnFunctions: Set<String> = [
        "above", "below", "equal", "bor", "band", "bnot", "bitor", "bitand",
        "sigmoid", "sign", "rand", "randint", "pow", "div", "mod", "log10",
        "ifcond", "memcpy", "sqr"
    ]

    public static func convert(milkText: String) throws -> [String: Any] {
        var baseVals: [String: Double] = [:]
        var initLines: [(Int, String)] = []
        var frameLines: [(Int, String)] = []
        var pixelLines: [(Int, String)] = []

        var shapeBase: [[String: Double]] = Array(repeating: ["enabled": 0], count: 4)
        var shapeInit: [[(Int, String)]] = Array(repeating: [], count: 4)
        var shapeFrame: [[(Int, String)]] = Array(repeating: [], count: 4)

        var waveBase: [[String: Double]] = Array(repeating: ["enabled": 0], count: 4)
        var waveInit: [[(Int, String)]] = Array(repeating: [], count: 4)
        var waveFrame: [[(Int, String)]] = Array(repeating: [], count: 4)
        var wavePoint: [[(Int, String)]] = Array(repeating: [], count: 4)

        var parsedAny = false
        let lines = milkText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("[") || line.hasPrefix("//") { continue }
            guard let eqIdx = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIdx]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }

            if let mapped = baseKeyMap[key], let num = Double(value) {
                baseVals[mapped] = num
                parsedAny = true
            } else if key.hasPrefix("per_frame_init_"), let n = Int(key.dropFirst("per_frame_init_".count)) {
                initLines.append((n, value))
                parsedAny = true
            } else if key.hasPrefix("per_frame_"), let n = Int(key.dropFirst("per_frame_".count)) {
                frameLines.append((n, value))
                parsedAny = true
            } else if key.hasPrefix("per_pixel_"), let n = Int(key.dropFirst("per_pixel_".count)) {
                pixelLines.append((n, value))
                parsedAny = true
            } else if key.hasPrefix("shapecode_") {
                if let (idx, prop) = parseIndexedProp(key, prefix: "shapecode_"), idx < 4, let num = Double(value) {
                    shapeBase[idx][prop] = num
                    parsedAny = true
                }
            } else if key.hasPrefix("wavecode_") {
                if let (idx, prop) = parseIndexedProp(key, prefix: "wavecode_"), idx < 4, let num = Double(value) {
                    waveBase[idx][prop] = num
                    parsedAny = true
                }
            } else if key.hasPrefix("shape_") {
                if let (idx, kind, n) = parseIndexedEquation(key, prefix: "shape_"), idx < 4 {
                    if kind == "init" { shapeInit[idx].append((n, value)); parsedAny = true }
                    else if kind == "per_frame" { shapeFrame[idx].append((n, value)); parsedAny = true }
                }
            } else if key.hasPrefix("wave_") {
                if let (idx, kind, n) = parseIndexedEquation(key, prefix: "wave_"), idx < 4 {
                    if kind == "init" { waveInit[idx].append((n, value)); parsedAny = true }
                    else if kind == "per_frame" { waveFrame[idx].append((n, value)); parsedAny = true }
                    else if kind == "per_point" { wavePoint[idx].append((n, value)); parsedAny = true }
                }
            }
        }

        guard parsedAny else {
            throw CustomVisualizerError.emptyMilkFile
        }

        let rawInit = joinOrdered(initLines)
        let rawFrame = joinOrdered(frameLines)
        let rawPixel = joinOrdered(pixelLines)

        let (initJS, frameJS, pixelJS) = compileSection(initEEL: rawInit, frameEEL: rawFrame, extraEEL: rawPixel)

        var shapes: [[String: Any]] = []
        for i in 0..<4 {
            let enabled = (shapeBase[i]["enabled"] ?? 0) != 0
            if enabled {
                let (sInit, sFrame, _) = compileSection(
                    initEEL: joinOrdered(shapeInit[i]),
                    frameEEL: joinOrdered(shapeFrame[i]),
                    extraEEL: ""
                )
                shapes.append([
                    "baseVals": shapeBase[i],
                    "init_eqs_str": sInit,
                    "frame_eqs_str": sFrame
                ])
            } else {
                shapes.append(["baseVals": ["enabled": 0]])
            }
        }

        var waves: [[String: Any]] = []
        for i in 0..<4 {
            let enabled = (waveBase[i]["enabled"] ?? 0) != 0
            if enabled {
                let (wInit, wFrame, wPoint) = compileSection(
                    initEEL: joinOrdered(waveInit[i]),
                    frameEEL: joinOrdered(waveFrame[i]),
                    extraEEL: joinOrdered(wavePoint[i])
                )
                waves.append([
                    "baseVals": waveBase[i],
                    "init_eqs_str": wInit,
                    "frame_eqs_str": wFrame,
                    "point_eqs_str": wPoint
                ])
            } else {
                waves.append(["baseVals": ["enabled": 0]])
            }
        }

        return [
            "baseVals": baseVals,
            "shapes": shapes,
            "waves": waves,
            "init_eqs_str": initJS,
            "frame_eqs_str": frameJS,
            "pixel_eqs_str": pixelJS,
            "warp": "",
            "comp": ""
        ]
    }

    // MARK: - EEL2 -> Butterchurn JS translation

    private static func compileSection(
        initEEL: String,
        frameEEL: String,
        extraEEL: String
    ) -> (initJS: String, frameJS: String, extraJS: String) {
        var userVars = Set<String>()
        let initBody = translateEEL(initEEL, collectingUserVars: &userVars)
        let frameBody = translateEEL(frameEEL, collectingUserVars: &userVars)
        let extraBody = translateEEL(extraEEL, collectingUserVars: &userVars)

        let preamble = userVars.sorted().map { "a.\($0)=0;" }.joined()
        return (preamble + initBody, frameBody, extraBody)
    }

    static func translateEEL(_ source: String, collectingUserVars userVars: inout Set<String>) -> String {
        guard !source.isEmpty else { return "" }
        let stripped = stripComments(source)
        let chars = Array(stripped)
        let n = chars.count
        var out = ""
        out.reserveCapacity(n * 2)

        var i = 0
        while i < n {
            let c = chars[i]

            // Numbers (including hex or decimals like 1.5e-3)
            if c.isNumber || (c == "." && i + 1 < n && chars[i + 1].isNumber) {
                let start = i
                i += 1
                while i < n && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E") {
                    if (chars[i] == "e" || chars[i] == "E") && i + 1 < n && (chars[i + 1] == "+" || chars[i + 1] == "-") {
                        i += 2
                    } else {
                        i += 1
                    }
                }
                out.append(contentsOf: chars[start..<i])
                continue
            }

            // Identifiers (variables or function calls)
            if c.isLetter || c == "_" {
                let start = i
                i += 1
                while i < n && (chars[i].isLetter || chars[i].isNumber || chars[i] == "_") {
                    i += 1
                }
                let ident = String(chars[start..<i])
                let lower = ident.lowercased()

                // Look ahead past whitespace for '(' to distinguish function call vs variable
                var j = i
                while j < n && chars[j].isWhitespace { j += 1 }
                let isCall = j < n && chars[j] == "("

                if isCall {
                    if lower == "if" {
                        out.append("ifcond")
                    } else if lower == "sqr" {
                        out.append("((function(x){return x*x;})")
                        // Rewrite `sqr(expr)` by letting the following `(...)` invoke the IIFE
                        out.append(")")
                    } else if let mathFn = mathFunctions[lower] {
                        out.append(mathFn)
                    } else if butterchurnFunctions.contains(lower) {
                        out.append(lower)
                    } else {
                        // Unknown function: map to Math if present or leave as-is
                        out.append(lower)
                    }
                } else {
                    if lower == "pi" {
                        out.append("Math.PI")
                    } else if lower == "e" {
                        out.append("Math.E")
                    } else {
                        out.append("a.")
                        out.append(lower)
                        if !builtinVars.contains(lower) {
                            userVars.insert(lower)
                        }
                    }
                }
                continue
            }

            // Operators / punctuation
            if c == "\n" {
                out.append(" ")
            } else {
                out.append(c)
            }
            i += 1
        }

        let trimmed = out.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        return trimmed.hasSuffix(";") ? trimmed : trimmed + ";"
    }

    private static func stripComments(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        let chars = Array(text)
        let n = chars.count
        var i = 0
        while i < n {
            if i + 1 < n && chars[i] == "/" && chars[i + 1] == "/" {
                i += 2
                while i < n && chars[i] != "\n" { i += 1 }
            } else if i + 1 < n && chars[i] == "/" && chars[i + 1] == "*" {
                i += 2
                while i + 1 < n && !(chars[i] == "*" && chars[i + 1] == "/") { i += 1 }
                i += 2
            } else {
                result.append(chars[i])
                i += 1
            }
        }
        return result
    }

    private static func joinOrdered(_ lines: [(Int, String)]) -> String {
        lines
            .sorted { $0.0 < $1.0 }
            .map(\.1)
            .joined(separator: "\n")
    }

    private static func parseIndexedProp(_ key: String, prefix: String) -> (Int, String)? {
        let rest = key.dropFirst(prefix.count)
        guard let underscore = rest.firstIndex(of: "_"),
              let idx = Int(rest[..<underscore])
        else { return nil }
        let prop = String(rest[rest.index(after: underscore)...])
        return (idx, prop)
    }

    private static func parseIndexedEquation(_ key: String, prefix: String) -> (Int, String, Int)? {
        let rest = key.dropFirst(prefix.count)
        guard let underscore = rest.firstIndex(of: "_"),
              let idx = Int(rest[..<underscore])
        else { return nil }
        let tail = String(rest[rest.index(after: underscore)...])
        for kind in ["per_frame", "per_point", "init"] {
            if tail.hasPrefix(kind) {
                let numStr = String(tail.dropFirst(kind.count)).trimmingCharacters(in: CharacterSet(charactersIn: "_"))
                if let n = Int(numStr) {
                    return (idx, kind, n)
                }
            }
        }
        return nil
    }
}
