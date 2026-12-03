import SwiftUI
import WidgetKit

@MainActor
@Observable
final class UsageModel {
    private let store = UsageStore()
    private(set) var snapshot: UsageSnapshot

    init() {
        snapshot = store.refresh()
    }

    func refresh() {
        snapshot = store.refresh()
    }

    func startNewPlan(gb: Double) {
        snapshot = store.startNewPlan(sizeBytes: DataFormat.bytes(fromGB: gb))
        LowDataNotifier.requestAuthorization()
        WidgetCenter.shared.reloadAllTimelines()
    }

    func calibrate(remainingGB: Double) {
        snapshot = store.calibrate(remainingBytes: DataFormat.bytes(fromGB: remainingGB))
        WidgetCenter.shared.reloadAllTimelines()
    }

    func resetRate() {
        snapshot = store.resetRate()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct ContentView: View {
    @State private var model = UsageModel()
    @State private var sheet: PlanSheet?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            VStack(spacing: 32) {
                Spacer()
                if model.snapshot.hasPlan {
                    UsageRing(snapshot: model.snapshot)
                } else {
                    noPlan
                }
                Spacer()
                buttons
                Text("Counts all cellular data. Keep cellular data off on your other SIM.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .navigationTitle("Revolut eSIM")
            .sheet(item: $sheet) { kind in
                PlanSetupView(kind: kind, snapshot: model.snapshot, onSave: { gb in
                    switch kind {
                    case .newPlan: model.startNewPlan(gb: gb)
                    case .calibrate: model.calibrate(remainingGB: gb)
                    }
                }, onResetRate: { model.resetRate() })
            }
        }
        // Real-time view: re-read the counters every second while the app is in the foreground.
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                model.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { WidgetCenter.shared.reloadAllTimelines() }
        }
    }

    private var noPlan: some View {
        ContentUnavailableView(
            "No plan yet",
            systemImage: "simcard",
            description: Text("Tap “New plan” and enter your plan size to start counting.")
        )
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            Button {
                sheet = .newPlan
            } label: {
                Label("New plan", systemImage: "plus.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)

            Button {
                sheet = .calibrate
            } label: {
                Label("Calibrate", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!model.snapshot.hasPlan)
        }
        .controlSize(.large)
    }
}

struct UsageRing: View {
    let snapshot: UsageSnapshot

    var body: some View {
        ZStack {
            Circle()
                .stroke(snapshot.level.color.opacity(0.18), lineWidth: 22)
            Circle()
                .trim(from: 0, to: snapshot.fractionLeft)
                .stroke(snapshot.level.color, style: StrokeStyle(lineWidth: 22, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut, value: snapshot.fractionLeft)

            VStack(spacing: 4) {
                Text(DataFormat.amount(snapshot.leftBytes))
                    .font(.system(size: 48, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                Text("left")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                Text("of \(DataFormat.planSize(snapshot.planSizeBytes)) · \(DataFormat.percent(snapshot.fractionUsed)) used")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .padding(36)
        }
        .frame(maxWidth: 300, maxHeight: 300)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    ContentView()
}
