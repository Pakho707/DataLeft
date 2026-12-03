import SwiftUI

enum PlanSheet: String, Identifiable {
    case newPlan, calibrate
    var id: String { rawValue }
}

/// Sheet for both "New plan" (enter plan size) and "Calibrate" (enter remaining from Revolut).
struct PlanSetupView: View {
    let kind: PlanSheet
    let snapshot: UsageSnapshot
    let onSave: (Double) -> Void
    var onResetRate: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    private var value: Double? { DataFormat.parseGB(text) }
    private var isValid: Bool {
        guard let value else { return false }
        switch kind {
        case .newPlan: return value > 0
        case .calibrate: return true
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField(placeholder, text: $text)
                            .keyboardType(.decimalPad)
                            .focused($focused)
                            .font(.title2.monospacedDigit())
                        Text("GB").foregroundStyle(.secondary)
                    }
                } header: {
                    Text(header)
                } footer: {
                    Text(footer)
                }

                if kind == .calibrate {
                    rateSection
                }
            }
            .navigationTitle(kind == .newPlan ? "New plan" : "Calibrate")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if let value { onSave(value) }
                        dismiss()
                    }
                    .disabled(!isValid)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents(kind == .calibrate ? [.large] : [.medium])
    }

    // MARK: Speed correction

    private var rateSection: some View {
        Section {
            LabeledContent("Revolut counts", value: rateText)
            if snapshot.rateScale != 1, let onResetRate {
                Button("Reset speed correction", role: .destructive) {
                    onResetRate()
                    dismiss()
                }
            }
        } header: {
            Text("Speed correction")
        } footer: {
            Text(rateFooter + " Revolut can lag a few hours behind: calibrate when you haven’t used data for a while.")
        }
    }

    private var rateText: String {
        "×" + snapshot.rateScale.formatted(.number.precision(.fractionLength(2)))
    }

    private var rateFooter: String {
        guard let counted = snapshot.countedSinceRateBase else {
            return "Calibrate now, then again after using at least \(DataFormat.amount(UsageState.minBytesToLearnRate)): DataLeft will learn how fast Revolut counts compared to this iPhone."
        }
        let missing = UsageState.minBytesToLearnRate - counted
        if missing > 0 {
            return "Calibrate again after about \(DataFormat.amount(missing)) more to learn how fast Revolut counts."
        }
        return snapshot.rateScale == 1
            ? "Enough data used: calibrating now will learn how fast Revolut counts."
            : "Learned from your calibrations. Each new calibration refines it."
    }

    private var placeholder: String {
        switch kind {
        case .newPlan: "10"
        case .calibrate: DataFormat.gbNumber(snapshot.leftBytes)
        }
    }

    private var header: String {
        switch kind {
        case .newPlan: "Plan size"
        case .calibrate: "Remaining in the Revolut app"
        }
    }

    private var footer: String {
        switch kind {
        case .newPlan:
            "Starts counting from zero now. Use this when you buy or top up a plan."
        case .calibrate:
            "Open Revolut → RevPoints → eSIM → your plan, and type the exact “remaining” number. DataLeft currently shows \(DataFormat.amount(snapshot.leftBytes))."
        }
    }
}
