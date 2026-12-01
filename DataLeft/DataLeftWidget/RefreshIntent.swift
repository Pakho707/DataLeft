import AppIntents
import WidgetKit

/// Runs when the widget's ↻ button is tapped: reads the counters right away and reloads.
struct RefreshIntent: AppIntent {
    static let title: LocalizedStringResource = "Refresh data left"
    static let description = IntentDescription("Reads the cellular counters and updates the widget.")

    func perform() async throws -> some IntentResult {
        UsageStore().refresh()
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
