import AppIntents
import SwiftUI
import WidgetKit

@main
struct NemoWidgetBundle: WidgetBundle {
    var body: some Widget {
        AskNemoWidget()
        LastAnswerWidget()
        AskNemoControl()
    }
}

// MARK: - Timeline

struct NemoEntry: TimelineEntry {
    let date: Date
    let last: NemoShared.LastAnswer?
}

struct NemoProvider: TimelineProvider {
    func placeholder(in context: Context) -> NemoEntry {
        NemoEntry(date: .now, last: .init(question: "Why is the sky blue?",
                                          answer: "Sunlight scatters off air, and blue scatters most.", date: .now))
    }

    func getSnapshot(in context: Context, completion: @escaping (NemoEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : NemoEntry(date: .now, last: NemoShared.last))
    }

    /// The app reloads timelines after each answer, so no scheduled refresh is needed.
    func getTimeline(in context: Context, completion: @escaping (Timeline<NemoEntry>) -> Void) {
        completion(Timeline(entries: [NemoEntry(date: .now, last: NemoShared.last)], policy: .never))
    }
}

// MARK: - Complication: one tap starts listening

struct AskNemoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "AskNemo", provider: NemoProvider()) { _ in
            AskNemoView()
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(NemoShared.askURL)
        }
        .configurationDisplayName("Ask Nemo")
        .description("Tap to start talking to Nemo.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

/// The app icon's colours: NVIDIA green bars on a deep green-black glow.
private extension Color {
    static let nemoGreen = Color(red: 0x76 / 255, green: 0xB9 / 255, blue: 0)
    static let nemoGlow = Color(red: 0.10, green: 0.20, blue: 0.02)
}

private struct AskNemoView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Ask Nemo", systemImage: "waveform")
        case .accessoryCorner:
            icon
                .widgetLabel("Ask Nemo")
        default:
            icon
                .accessibilityLabel("Ask Nemo")
        }
    }

    /// Full-colour faces show the real app icon; tinted faces get the waveform in the face's tint.
    @ViewBuilder private var icon: some View {
        if renderingMode == .fullColor {
            Image("NemoIcon")
                .resizable()
                .scaledToFill()
                .clipShape(.circle)
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold))
                    .widgetAccentable()
            }
        }
    }
}

// MARK: - Smart Stack / rectangular: your last answer

struct LastAnswerWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LastAnswer", provider: NemoProvider()) { entry in
            LastAnswerView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
                .widgetURL(entry.last == nil ? NemoShared.askURL : NemoShared.openURL)
        }
        .configurationDisplayName("Nemo")
        .description("Your latest answer from Nemo.")
        .supportedFamilies([.accessoryRectangular])
    }
}

private struct LastAnswerView: View {
    let entry: NemoEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Label("Nemo", systemImage: "waveform")
                .font(.headline)
                .foregroundStyle(Color.nemoGreen)
                .widgetAccentable()
            if let last = entry.last {
                Text(last.answer)
                    .font(.caption)
                    .lineLimit(3)
            } else {
                Text("Tap to ask anything")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Control Center button

struct AskNemoControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "AskNemoControl") {
            ControlWidgetButton(action: AskNimIntent()) {
                Label("Ask Nemo", systemImage: "waveform")
            }
            .tint(Color.nemoGreen)
        }
        .displayName("Ask Nemo")
        .description("Opens Nemo, listening.")
    }
}
