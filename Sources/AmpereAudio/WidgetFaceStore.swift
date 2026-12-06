import Darwin
import Foundation

/// Snapshot of the player face drawn by the 1×1 desktop widget.
///
/// The app writes `widget-face.json`. The widget reads it. Button presses go
/// the other way, through `widget-commands.json`, because a widget extension
/// cannot touch the audio engine.
public struct WidgetFace: Codable, Equatable, Sendable {
    public var modeLabel: String
    public var title: String
    public var subtitle: String
    public var statusLeft: String
    public var statusRight: String
    /// True while radio or a local file is actually playing.
    public var isPlaying: Bool
    /// Output volume in `0...1`.
    public var volume: Double
    /// Sixteen normalized spectrum bars (`0...1`), low band to high.
    public var bars: [Float]
    public var updatedAt: Date

    public init(
        modeLabel: String,
        title: String,
        subtitle: String,
        statusLeft: String,
        statusRight: String,
        isPlaying: Bool,
        volume: Double,
        bars: [Float],
        updatedAt: Date
    ) {
        self.modeLabel = modeLabel
        self.title = title
        self.subtitle = subtitle
        self.statusLeft = statusLeft
        self.statusRight = statusRight
        self.isPlaying = isPlaying
        self.volume = volume
        self.bars = bars
        self.updatedAt = updatedAt
    }

    /// Shown before Ampere has written a face, and in the widget gallery.
    public static let idle = WidgetFace(
        modeLabel: "Ready",
        title: "Nothing queued",
        subtitle: "Open Ampere to play",
        statusLeft: "—",
        statusRight: "—",
        isPlaying: false,
        volume: 0.85,
        bars: Array(repeating: 0.06, count: WidgetFaceStore.barCount),
        updatedAt: .distantPast
    )

    /// Pause icon and moving bars only while the app is still publishing.
    public var showsPlaying: Bool {
        isPlaying && Date().timeIntervalSince(updatedAt) < 10.0
    }
}

public enum WidgetTransport: String, Codable, Sendable, CaseIterable {
    case previous
    case toggle
    case stop
    case next
    case volumeDown
    case volumeUp
}

public enum WidgetFaceStore {
    public static let widgetKind = "AmperePlayer"
    public static let barCount = 16
    public static let faceFileName = "widget-face.json"
    public static let commandFileName = "widget-commands.json"
    /// Cross-process notes. The widget is sandboxed, so a file in Application
    /// Support is only a best effort; these notes carry the face and the buttons.
    public static let faceNote = Notification.Name("dev.rascalworks.ampere.widget-face")
    public static let commandNote = Notification.Name("dev.rascalworks.ampere.widget-command")

    public static func darwinCommandName(_ action: WidgetTransport) -> String {
        "dev.rascalworks.ampere.widget.\(action.rawValue)"
    }

    private static let lock = NSLock()

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// `~/Library/Application Support/Ampere`, resolved from the real home
    /// directory. A sandboxed widget's `NSHomeDirectory()` is its container, so
    /// both sides use the passwd entry and the widget is entitled to that path.
    public static func liveDirectory() -> URL {
        let home: String
        if let pointer = getpwuid(getuid()), let dir = pointer.pointee.pw_dir {
            home = String(cString: dir)
        } else {
            home = NSHomeDirectory()
        }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appendingPathComponent("Library/Application Support/Ampere", isDirectory: true)
    }

    public static func save(_ face: WidgetFace, to directory: URL) throws {
        try write(face, named: faceFileName, in: directory)
    }

    public static func save(_ face: WidgetFace) {
        try? save(face, to: liveDirectory())
    }

    public static func load(from directory: URL) -> WidgetFace {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(faceFileName)),
              let face = try? makeDecoder().decode(WidgetFace.self, from: data),
              face.bars.count == barCount
        else {
            return .idle
        }
        return face
    }

    public static func load() -> WidgetFace {
        load(from: liveDirectory())
    }

    public static func post(_ action: WidgetTransport, to directory: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var queue = readQueue(in: directory)
        queue.append(WidgetCommand(id: UUID().uuidString, action: action.rawValue))
        if queue.count > 16 {
            queue.removeFirst(queue.count - 16)
        }
        let data = try makeEncoder().encode(queue)
        try writeAtomically(data, named: commandFileName, in: directory)
    }

    public static func post(_ action: WidgetTransport) {
        try? post(action, to: liveDirectory())
        announce(action)
    }

    /// Pushes the face to a running widget. The JSON rides in the notification
    /// object because a sandboxed widget often cannot read the face file.
    public static func broadcast(_ face: WidgetFace) {
        guard let data = try? makeEncoder().encode(face),
              let json = String(data: data, encoding: .utf8)
        else { return }
        DistributedNotificationCenter.default().postNotificationName(
            faceNote,
            object: json,
            userInfo: ["json": json],
            deliverImmediately: true
        )
    }

    /// Tells the running app which transport button was pressed.
    public static func announce(_ action: WidgetTransport) {
        DistributedNotificationCenter.default().postNotificationName(
            commandNote,
            object: action.rawValue,
            userInfo: ["action": action.rawValue],
            deliverImmediately: true
        )
        let name = CFNotificationName(darwinCommandName(action) as CFString)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            name,
            nil,
            nil,
            true
        )
    }

    public static func face(from notification: Notification) -> WidgetFace? {
        let json = (notification.object as? String)
            ?? (notification.userInfo?["json"] as? String)
        return face(fromJSON: json)
    }

    public static func command(from notification: Notification) -> WidgetTransport? {
        let raw = (notification.object as? String)
            ?? (notification.userInfo?["action"] as? String)
        guard let raw else { return nil }
        return WidgetTransport(rawValue: raw)
    }

    public static func face(fromJSON json: String?) -> WidgetFace? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        guard let face = try? makeDecoder().decode(WidgetFace.self, from: data),
              face.bars.count == barCount
        else { return nil }
        return face
    }

    /// Removes and returns the oldest pending control, if there is one.
    public static func takeCommand(from directory: URL) -> WidgetTransport? {
        lock.lock()
        defer { lock.unlock() }
        var queue = readQueue(in: directory)
        guard !queue.isEmpty else { return nil }
        let first = queue.removeFirst()
        let url = directory.appendingPathComponent(commandFileName)
        if queue.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else if let data = try? makeEncoder().encode(queue) {
            try? writeAtomically(data, named: commandFileName, in: directory)
        }
        return WidgetTransport(rawValue: first.action)
    }

    public static func takeCommand() -> WidgetTransport? {
        takeCommand(from: liveDirectory())
    }

    private struct WidgetCommand: Codable {
        var id: String
        var action: String
    }

    private static func readQueue(in directory: URL) -> [WidgetCommand] {
        let url = directory.appendingPathComponent(commandFileName)
        guard let data = try? Data(contentsOf: url),
              let queue = try? makeDecoder().decode([WidgetCommand].self, from: data)
        else {
            return []
        }
        return queue
    }

    /// Caller must not hold `lock`. `readQueue` and `writeAtomically` assume they are already inside it.
    private static func write<T: Encodable>(_ value: T, named name: String, in directory: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try makeEncoder().encode(value)
        try writeAtomically(data, named: name, in: directory)
    }

    private static func writeAtomically(_ data: Data, named name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        let temporary = directory.appendingPathComponent(".\(name).\(UUID().uuidString).tmp")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }
}
