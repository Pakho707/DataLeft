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
        .presentationDetents([.medium])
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
