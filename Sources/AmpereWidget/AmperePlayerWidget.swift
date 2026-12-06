import AppIntents
import SwiftUI
import WidgetKit

@main
struct AmpereWidgets: WidgetBundle {
    var body: some Widget {
        AmperePlayerWidget()
    }
}

struct AmperePlayerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetFaceStore.widgetKind, provider: PlayerFaceProvider()) { entry in
            AmperePlayerWidgetView(face: entry.face)
        }
        .configurationDisplayName("Ampere Player")
        .description("Station, now playing, and playback controls.")
        .supportedFamilies([.systemSmall])
        .contentMarginsDisabled()
        .containerBackgroundRemovable(false)
    }
}

struct PlayerFaceEntry: TimelineEntry {
    let date: Date
    let face: WidgetFace
}

struct PlayerFaceProvider: TimelineProvider {
    func placeholder(in context: Context) -> PlayerFaceEntry {
        PlayerFaceEntry(date: .now, face: .idle)
    }

    func getSnapshot(in context: Context, completion: @escaping (PlayerFaceEntry) -> Void) {
        completion(PlayerFaceEntry(date: .now, face: WidgetFaceStore.load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PlayerFaceEntry>) -> Void) {
        let entry = PlayerFaceEntry(date: .now, face: WidgetFaceStore.load())
        let next = Date().addingTimeInterval(15 * 60)
        completion(Timeline(entries: [entry], policy: .after(next)))
    }
}

struct AmpereTransportIntent: AppIntent {
    static let title: LocalizedStringResource = "Ampere Transport"
    static let isDiscoverable: Bool = false
    static let openAppWhenRun: Bool = false

    @Parameter(title: "Action")
    var action: String

    init() {
        action = WidgetTransport.toggle.rawValue
    }

    init(action: WidgetTransport) {
        self.action = action.rawValue
    }

    func perform() async throws -> some IntentResult {
        guard let command = WidgetTransport(rawValue: action) else {
            return .result()
        }
        WidgetFaceStore.post(command)
        return .result()
    }
}

/// Square player face: station readout, now playing, transport, and volume.
struct AmperePlayerWidgetView: View {
    let face: WidgetFace
    @Environment(\.widgetRenderingMode) private var renderingMode

    private static let chassisGradient = LinearGradient(
        stops: [
            .init(color: Color(red: 0.290, green: 0.337, blue: 0.392), location: 0.0),
            .init(color: Color(red: 0.173, green: 0.212, blue: 0.259), location: 0.14),
            .init(color: Color(red: 0.122, green: 0.153, blue: 0.188), location: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let glassChassisGradient = LinearGradient(
        stops: [
            .init(color: Color.primary.opacity(0.11), location: 0.0),
            .init(color: Color.primary.opacity(0.05), location: 1.0)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let glass = renderingMode != .fullColor
        let current = resolvedFace
        PlayerFaceLayout(face: current, glass: glass)
            .background {
                if glass {
                    Self.glassChassisGradient
                } else {
                    Self.chassisGradient
                }
            }
            .containerBackground(for: .widget) {
                if glass {
                    Self.glassChassisGradient
                } else {
                    Self.chassisGradient
                }
            }
    }

    private var resolvedFace: WidgetFace {
        let disk = WidgetFaceStore.load()
        return disk.updatedAt > face.updatedAt ? disk : face
    }
}

private struct PlayerFaceLayout: View {
    let face: WidgetFace
    /// In `.accented` / `.vibrant` desktop modes, WidgetKit tints by alpha:
    /// `1.0`-alpha dark plates become solid white blocks, while `0.0`-alpha
    /// plates look like a bare wireframe. Layered translucent fills (`0.12...0.34`)
    /// preserve shaded LCD/keycap surfaces with crisp `1.0`-alpha text on top.
    let glass: Bool

    private var playing: Bool { face.showsPlaying }

    var body: some View {
        VStack(spacing: 4) {
            headerRow
                .frame(height: 12)

            lcd
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 4) {
                transportButton("backward.end.fill", .previous, main: false)
                transportButton(playing ? "pause.fill" : "play.fill", .toggle, main: true)
                transportButton("stop.fill", .stop, main: false)
                transportButton("forward.end.fill", .next, main: false)
            }
            .frame(height: 23)

            volumeRow
                .frame(height: 14)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
    }

    private var headerRow: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(
                    glass
                        ? AnyShapeStyle(Color.primary.opacity(playing ? 0.9 : 0.35))
                        : AnyShapeStyle(playing ? Color(red: 0.25, green: 0.95, blue: 0.65) : Color.white.opacity(0.28))
                )
                .frame(width: 4, height: 4)
                .widgetAccentable(playing)

            Text("AMPERE PLAYER")
                .font(.system(size: 8, weight: .bold))
                .tracking(1.3)
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(Color.primary.opacity(0.88))
                        : AnyShapeStyle(Color(red: 0.835, green: 0.867, blue: 0.902))
                )

            Spacer(minLength: 0)

            Text(face.modeLabel.uppercased())
                .font(.system(size: 7, weight: .bold))
                .tracking(0.6)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(.primary)
                        : AnyShapeStyle(Color(red: 0.718, green: 0.953, blue: 1.0))
                )
                .background(
                    Capsule()
                        .fill(
                            glass
                                ? Color.primary.opacity(playing ? 0.26 : 0.16)
                                : Color(red: 0.055, green: 0.220, blue: 0.298)
                        )
                )
                .widgetAccentable(playing)
        }
    }

    private var lcd: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("AMPERE")
                    .font(.system(size: 9.5, weight: .heavy))
                    .tracking(1.1)
                    .foregroundStyle(
                        glass
                            ? AnyShapeStyle(.primary)
                            : AnyShapeStyle(Color(red: 0.718, green: 0.953, blue: 1.0))
                    )
                    .widgetAccentable()

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Text(face.statusLeft)
                    Text("/")
                        .opacity(0.55)
                    Text(face.statusRight)
                }
                .font(.system(size: 8.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(Color.primary.opacity(0.85))
                        : AnyShapeStyle(Color(red: 0.604, green: 0.910, blue: 1.0))
                )
            }

            Spacer(minLength: 0)

            Text(face.title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(.primary)
                        : AnyShapeStyle(Color(red: 0.865, green: 0.988, blue: 1.0))
                )
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Text(face.subtitle)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(Color.primary.opacity(0.76))
                        : AnyShapeStyle(Color(red: 0.465, green: 0.775, blue: 0.860))
                )
                .lineLimit(2)
                .minimumScaleFactor(0.8)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if glass {
                LinearGradient(
                    colors: [
                        Color.primary.opacity(0.18),
                        Color.primary.opacity(0.10)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.027, green: 0.082, blue: 0.122),
                        Color(red: 0.016, green: 0.063, blue: 0.094),
                        Color(red: 0.027, green: 0.094, blue: 0.125)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(
                    glass
                        ? Color.primary.opacity(0.32)
                        : Color(red: 0.110, green: 0.275, blue: 0.355),
                    lineWidth: 1
                )
        )
    }

    private func transportButton(_ symbol: String, _ action: WidgetTransport, main: Bool) -> some View {
        Button(intent: AmpereTransportIntent(action: action)) {
            transportGlyph(symbol, main: main)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if glass {
                        LinearGradient(
                            colors: main
                                ? [
                                    Color.primary.opacity(0.34),
                                    Color.primary.opacity(0.19)
                                ]
                                : [
                                    Color.primary.opacity(0.24),
                                    Color.primary.opacity(0.13)
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .widgetAccentable(main)
                    } else {
                        LinearGradient(
                            colors: main
                                ? [
                                    Color(red: 0.06, green: 0.44, blue: 0.56),
                                    Color(red: 0.26, green: 0.14, blue: 0.38)
                                ]
                                : [
                                    Color(red: 0.361, green: 0.420, blue: 0.486),
                                    Color(red: 0.180, green: 0.224, blue: 0.275)
                                ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(
                            glass
                                ? Color.primary.opacity(main ? 0.72 : 0.38)
                                : (main
                                    ? Color(red: 0.0, green: 0.941, blue: 1.0).opacity(0.65)
                                    : Color(red: 0.545, green: 0.596, blue: 0.659)),
                            lineWidth: main ? 1.2 : 1
                        )
                        .widgetAccentable(main)
                )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityName(action))
    }

    private func transportGlyph(_ symbol: String, main: Bool) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(
                glass
                    ? AnyShapeStyle(.primary)
                    : AnyShapeStyle(
                        main
                            ? (playing ? Color.white : Color(red: 0.749, green: 0.965, blue: 1.0))
                            : Color(red: 0.863, green: 0.918, blue: 0.957)
                    )
            )
            .widgetAccentable(main)
    }

    private var volumeRow: some View {
        HStack(spacing: 5) {
            Text("VOL")
                .font(.system(size: 7, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(
                    glass
                        ? AnyShapeStyle(Color.primary.opacity(0.82))
                        : AnyShapeStyle(Color(red: 0.773, green: 0.816, blue: 0.859))
                )

            ZStack {
                GeometryReader { geo in
                    let width = max(1, geo.size.width)
                    let progress = CGFloat(min(1, max(0, face.volume)))
                    let thumbX = progress * (width - 10) + 5
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(glass ? Color.primary.opacity(0.20) : Color.black.opacity(0.50))
                            .frame(height: 5)
                        Capsule()
                            .fill(
                                glass
                                    ? AnyShapeStyle(Color.primary.opacity(0.82))
                                    : AnyShapeStyle(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 0.30, green: 0.78, blue: 0.98),
                                                Color(red: 0.58, green: 0.94, blue: 1.0)
                                            ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                            )
                            .frame(width: max(5, thumbX), height: 5)
                            .widgetAccentable()
                        Circle()
                            .fill(glass ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(red: 0.78, green: 0.95, blue: 1.0)))
                            .frame(width: 9, height: 9)
                            .position(x: thumbX, y: geo.size.height / 2)
                            .widgetAccentable()
                    }
                }
                .allowsHitTesting(false)

                HStack(spacing: 0) {
                    Button(intent: AmpereTransportIntent(action: .volumeDown)) {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Volume down")
                    Button(intent: AmpereTransportIntent(action: .volumeUp)) {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Volume up")
                }
            }
        }
    }

    private func accessibilityName(_ action: WidgetTransport) -> String {
        switch action {
        case .previous: return "Previous"
        case .toggle: return playing ? "Pause" : "Play"
        case .stop: return "Stop"
        case .next: return "Next"
        case .volumeDown: return "Volume down"
        case .volumeUp: return "Volume up"
        }
    }
}
