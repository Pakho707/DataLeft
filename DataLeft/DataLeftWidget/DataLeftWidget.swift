import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Timeline

struct UsageEntry: TimelineEntry {
    let date: Date
    let snapshot: UsageSnapshot
}

struct UsageProvider: TimelineProvider {
    /// iOS decides the real interval (roughly 40–70 refreshes a day); this is only a request.
    static let refreshInterval: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> UsageEntry {
        UsageEntry(date: .now, snapshot: .sample)
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        if context.isPreview {
            completion(UsageEntry(date: .now, snapshot: .sample))
        } else {
            completion(UsageEntry(date: .now, snapshot: UsageStore().refresh()))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        let now = Date.now
        let entry = UsageEntry(date: now, snapshot: UsageStore().refresh(now: now))
        completion(Timeline(entries: [entry], policy: .after(now.addingTimeInterval(Self.refreshInterval))))
    }
}

// MARK: - Widget

@main
struct DataLeftWidgetBundle: WidgetBundle {
    var body: some Widget {
        DataLeftWidget()
    }
}

struct DataLeftWidget: Widget {
    let kind = "DataLeftWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: UsageProvider()) { entry in
            DataLeftWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Data left")
        .description("Data remaining on your Revolut eSIM.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryCircular, .accessoryInline])
    }
}

struct DataLeftWidgetView: View {
    let entry: UsageEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular: CircularView(snapshot: entry.snapshot)
        case .accessoryInline: InlineView(snapshot: entry.snapshot)
        case .systemMedium: MediumView(snapshot: entry.snapshot)
        default: SmallView(snapshot: entry.snapshot)
        }
    }
}

// MARK: - Home screen

private struct RefreshButton: View {
    var body: some View {
        Button(intent: RefreshIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.footnote.weight(.semibold))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .accessibilityLabel("Refresh")
    }
}

private struct UpdatedLabel: View {
    let date: Date
    var body: some View {
        // `.relative` keeps ticking on its own between timeline reloads.
        Text("Updated \(Text(date, style: .relative)) ago")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

private struct NoPlanView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Revolut eSIM").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Spacer()
            Text("Open DataLeft to set up your plan").font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct UsageText: View {
    let snapshot: UsageSnapshot
    var big: Font = .system(size: 28, weight: .bold, design: .rounded)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Revolut eSIM")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(DataFormat.amount(snapshot.leftBytes))
                .font(big)
                .foregroundStyle(snapshot.level.color)
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
            Text("left · \(DataFormat.percent(snapshot.fractionUsed)) used")
                .font(.caption)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text("of \(DataFormat.planSize(snapshot.planSizeBytes))")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

private struct SmallView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        if !snapshot.hasPlan {
            NoPlanView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                UsageText(snapshot: snapshot)
                Spacer(minLength: 4)
                HStack(alignment: .bottom) {
                    UpdatedLabel(date: snapshot.lastUpdated)
                    Spacer(minLength: 4)
                    RefreshButton()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MediumView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        if !snapshot.hasPlan {
            NoPlanView()
        } else {
            HStack(spacing: 16) {
                ZStack {
                    Circle().stroke(snapshot.level.color.opacity(0.2), lineWidth: 12)
                    Circle()
                        .trim(from: 0, to: snapshot.fractionLeft)
                        .stroke(snapshot.level.color, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Text(DataFormat.percent(snapshot.fractionLeft))
                        .font(.headline.monospacedDigit())
                }
                .padding(6)

                VStack(alignment: .leading, spacing: 0) {
                    UsageText(snapshot: snapshot, big: .system(size: 32, weight: .bold, design: .rounded))
                    Spacer(minLength: 4)
                    HStack(alignment: .bottom) {
                        UpdatedLabel(date: snapshot.lastUpdated)
                        Spacer(minLength: 4)
                        RefreshButton()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - Lock screen

private struct CircularView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        Gauge(value: snapshot.hasPlan ? snapshot.fractionLeft : 0) {
            Text("GB")
        } currentValueLabel: {
            Text(snapshot.hasPlan ? DataFormat.gbNumber(snapshot.leftBytes, decimals: 1) : "–")
                .monospacedDigit()
        }
        .gaugeStyle(.accessoryCircular)
        .widgetAccentable()
    }
}

private struct InlineView: View {
    let snapshot: UsageSnapshot

    var body: some View {
        if snapshot.hasPlan {
            Text("\(DataFormat.amount(snapshot.leftBytes, decimals: 1)) left")
        } else {
            Text("No eSIM plan set")
        }
    }
}

// MARK: - Previews

#Preview("Small", as: .systemSmall) {
    DataLeftWidget()
} timeline: {
    UsageEntry(date: .now, snapshot: .sample)
}

#Preview("Medium", as: .systemMedium) {
    DataLeftWidget()
} timeline: {
    UsageEntry(date: .now, snapshot: .sample)
}

#Preview("Circular", as: .accessoryCircular) {
    DataLeftWidget()
} timeline: {
    UsageEntry(date: .now, snapshot: .sample)
}
