#if os(macOS)
import SwiftUI

/// A third-party component that ships inside the app bundle, paired with the
/// licence text that travels beside it in `Resources/Licenses`.
///
/// Adding a dependency means adding a `*-LICENSE.txt` there and one entry here;
/// the file is read from the bundle at display time, so nothing is duplicated in
/// code.
struct BundledComponent: Identifiable {
    let id: String
    let name: String
    /// Short licence label shown under the name ("MIT", "BSD-3-Clause", …).
    let license: String
    let copyright: String
    /// Where the code lives upstream, shown to make the provenance checkable.
    let source: String
    /// Extra attribution that does not belong in the licence text itself.
    var notice: String?
    /// Base name of the bundled licence file, without the `.txt` extension.
    let file: String

    var text: String {
        let url = BundledResources.bundle.url(forResource: file, withExtension: "txt", subdirectory: "Licenses")
            ?? BundledResources.bundle.url(forResource: file, withExtension: "txt")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else {
            return "The licence text for \(name) is missing from this build (\(file).txt)."
        }
        return text
    }

    /// Everything that ships with the native app. The Swift package itself has no
    /// external dependencies, so this is just the visualizer engine and its
    /// preset collection, both vendored into the app bundle.
    static let all: [BundledComponent] = [
        BundledComponent(
            id: "butterchurn",
            name: "Butterchurn",
            license: "MIT",
            copyright: "Copyright © 2013–2018 Jordan Berg",
            source: "github.com/jberg/butterchurn",
            file: "Butterchurn-LICENSE"
        ),
        BundledComponent(
            id: "butterchurn-presets",
            name: "Butterchurn Presets",
            license: "MIT",
            copyright: "Copyright © 2013–2018 Jordan Berg",
            source: "github.com/jberg/butterchurn-presets",
            notice: """
                The preset data is derived from the MilkDrop preset collection. \
                The collection is distributed under this licence; each preset \
                remains the work of the author who originally wrote it.
                """,
            file: "ButterchurnPresets-LICENSE"
        )
    ]
}

/// Help ▸ Licenses. A sheet rather than a separate window, so it cannot become
/// the app's main window (which the deck reads to drive always-on-top, compact
/// mode and fullscreen).
struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String = BundledComponent.all.first?.id ?? ""

    private var selected: BundledComponent? {
        BundledComponent.all.first { $0.id == selection } ?? BundledComponent.all.first
    }

    var body: some View {
        VStack(spacing: 0) {
            heading
            Divider().overlay(AmperePalette.stroke)
            HStack(spacing: 0) {
                componentList
                    .frame(width: 208)
                Divider().overlay(AmperePalette.stroke)
                detail
            }
            Divider().overlay(AmperePalette.stroke)
            footer
        }
        .frame(width: 640, height: 470)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.098, green: 0.110, blue: 0.157),
                    Color(red: 0.055, green: 0.063, blue: 0.098)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .preferredColorScheme(.dark)
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("LICENSES")
                .font(.system(size: 12, weight: .bold))
                .tracking(2.0)
                .foregroundStyle(AmperePalette.neonCyan)
            Spacer()
            Text("Open source components in this build")
                .font(.system(size: 11))
                .foregroundStyle(AmperePalette.textDim)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var componentList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(BundledComponent.all) { component in
                    Button {
                        selection = component.id
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(component.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(
                                    component.id == selection
                                        ? AmperePalette.neonCyan
                                        : AmperePalette.textPrimary
                                )
                            Text(component.license)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(AmperePalette.textDim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(
                                    component.id == selection
                                        ? AmperePalette.neonCyan.opacity(0.12)
                                        : Color.clear
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(8)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let component = selected {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(component.name)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(AmperePalette.textPrimary)
                    Text(component.license)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(AmperePalette.neonCyan)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Capsule().fill(AmperePalette.neonCyan.opacity(0.14))
                        )
                }
                Text(component.copyright)
                    .font(.system(size: 11))
                    .foregroundStyle(AmperePalette.textDim)
                Text(component.source)
                    .font(.system(size: 11))
                    .foregroundStyle(AmperePalette.textDim)

                if let notice = component.notice {
                    Text(notice)
                        .font(.system(size: 11))
                        .foregroundStyle(AmperePalette.textDim)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }

                ScrollView {
                    Text(component.text)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(AmperePalette.textPrimary.opacity(0.9))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.black.opacity(0.35))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(AmperePalette.stroke, lineWidth: 1)
                )
            }
            .padding(14)
        }
    }

    private var footer: some View {
        HStack {
            Text("Ampere itself is not affiliated with Winamp.")
                .font(.system(size: 10.5))
                .foregroundStyle(AmperePalette.textDim)
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
#endif
