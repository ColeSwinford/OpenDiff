import OpenDiffKit
import SwiftUI

struct QuickOdometerSheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicle: Vehicle

    @State private var odometerText: String = ""
    @State private var date: String = todayIsoDate()
    @State private var notes: String = ""
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isOdometerFocused: Bool = false
    @State private var didRequestInitialFocus: Bool = false
    @FocusState private var isNotesFocused: Bool

    private var currentOdometer: Int64? {
        if vehicle.id == store.selectedVehicleId {
            return store.currentOdometer
        }
        return nil
    }

    private var parsedPositiveOdometer: Int64? {
        let trimmed = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Formatting.parseOdometer(trimmed), value > 0 else {
            return nil
        }
        return value
    }

    private var odometerValidationError: String? {
        let trimmed = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Required"
        }
        guard let value = Formatting.parseOdometer(trimmed), value > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var positiveDelta: Int64? {
        guard let currentOdometer, let parsedPositiveOdometer, parsedPositiveOdometer > currentOdometer else {
            return nil
        }
        return parsedPositiveOdometer - currentOdometer
    }

    private var isLowerThanCurrent: Bool {
        guard let currentOdometer, let parsedPositiveOdometer else {
            return false
        }
        return parsedPositiveOdometer < currentOdometer
    }

    var body: some View {
        NavigationStack {
            Form {
                if let inlineError {
                    Section {
                        Text(inlineError)
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }

                Section {
                    HStack(spacing: 12) {
                        VehicleAvatarView(
                            icon: vehicle.icon,
                            colorHex: vehicle.colorHex,
                            size: 40
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            Text(Formatting.vehicleTitle(vehicle))
                                .font(.headline)
                            Text(
                                currentOdometer.map { "Current: \(Formatting.odometer($0))" }
                                    ?? "Current: Not recorded"
                            )
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        }

                        Spacer()
                    }
                    .padding(.vertical, 2)
                }

                Section("New Reading") {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Odometer (mi)") {
                            NumericTextField(
                                placeholder: "Required",
                                text: $odometerText,
                                keyboardType: .numberPad,
                                textAlignment: .right,
                                isFocused: $isOdometerFocused
                            )
                            .openDiffNumeric()
                        }

                        if let positiveDelta {
                            HStack {
                                Spacer()
                                StatusPill(
                                    text: "+\(Formatting.odometer(positiveDelta))",
                                    systemImage: "arrow.up.right",
                                    color: .green
                                )
                                .openDiffNumeric()
                            }
                        }
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && odometerValidationError != nil,
                        message: odometerValidationError
                    )

                    if isLowerThanCurrent, let currentOdometer {
                        Label(
                            "Entered reading is lower than current (\(Formatting.odometer(currentOdometer))).",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }

                    IsoDatePickerRow(title: "Date", isoDate: $date)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Add optional note", text: $notes)
                            .submitLabel(.done)
                            .focused($isNotesFocused)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle("Update Odometer")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        isOdometerFocused = false
                        isNotesFocused = false
                        dismissKeyboard()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(isSaving)
                }
            }
            .onAppear {
                if !didRequestInitialFocus {
                    didRequestInitialFocus = true
                    DispatchQueue.main.async {
                        isOdometerFocused = true
                    }
                }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        guard let odometer = parsedPositiveOdometer else {
            hasAttemptedSave = true
            isNotesFocused = false
            isOdometerFocused = true
            OpenDiffHaptics.warning()
            return
        }

        isOdometerFocused = false
        isNotesFocused = false
        dismissKeyboard()

        let trimmedDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true

        Task { @MainActor in
            do {
                try await store.createOdometerEntry(
                    NewOdometerEntry(
                        vehicleId: vehicle.id,
                        date: trimmedDate,
                        odometer: odometer,
                        notes: trimmedNotes.isEmpty ? nil : trimmedNotes
                    )
                )
                OpenDiffHaptics.success()
                dismiss()
            } catch {
                isSaving = false
                inlineError = store.describeError(error)
                OpenDiffHaptics.error()
            }
        }
    }
}
