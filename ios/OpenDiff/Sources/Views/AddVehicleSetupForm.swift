import OpenDiffKit
import SwiftUI

extension BaselineMaintenanceDraft {
    var intervalSummary: String {
        var parts: [String] = []
        if let intervalMiles, intervalMiles > 0 {
            parts.append(Formatting.odometer(intervalMiles))
        }
        if let intervalDays, intervalDays > 0 {
            let daysLabel = intervalDays == 1 ? "1 day" : "\(intervalDays) days"
            parts.append(daysLabel)
        }
        guard !parts.isEmpty else {
            return "Tap to set interval"
        }
        return "Every " + parts.joined(separator: " · ")
    }
}

struct VehicleSetupInput {
    let newVehicle: NewVehicle
    let initialOdometer: Int64?
    let baselineDrafts: [BaselineMaintenanceDraft]
}

struct AddVehicleSetupForm<FooterContent: View>: View {
    private enum FocusField: Hashable {
        case emoji
        case make
        case model
        case vin
        case licensePlate
        case notes
    }

    @EnvironmentObject private var store: OpenDiffStore

    let isOnboarding: Bool
    @Binding var pendingCreatedVehicleId: Int64?
    let externalNotice: String?
    let externalError: String?
    let onClearExternalMessages: () -> Void
    let onCancel: () -> Void
    let onSkip: (() -> Void)?
    let onCompleted: (_ createdVehicle: Vehicle?, _ hasEnabledRules: Bool) -> Void
    @ViewBuilder let footerContent: (_ prepareInput: @escaping () -> VehicleSetupInput?) -> FooterContent

    @State private var icon: String = OpenDiffClient.defaultVehicleIcon
    @State private var colorHex: String = OpenDiffClient.defaultVehicleColorHex
    @State private var yearText: String = ""
    @State private var make: String = ""
    @State private var model: String = ""
    @State private var odometerText: String = ""
    @State private var vin: String = ""
    @State private var licensePlate: String = ""
    @State private var notes: String = ""
    @State private var baselineDrafts: [BaselineMaintenanceDraft] = BaselineMaintenanceDraft.defaults()
    @State private var isSaving: Bool = false
    @State private var inlineError: String?
    @State private var editingDraft: BaselineMaintenanceDraft?
    @State private var isYearFocused: Bool = false
    @State private var isOdometerFocused: Bool = false

    @FocusState private var focusedField: FocusField?

    init(
        isOnboarding: Bool,
        pendingCreatedVehicleId: Binding<Int64?>,
        externalNotice: String? = nil,
        externalError: String? = nil,
        onClearExternalMessages: @escaping () -> Void = {},
        onCancel: @escaping () -> Void,
        onSkip: (() -> Void)? = nil,
        onCompleted: @escaping (_ createdVehicle: Vehicle?, _ hasEnabledRules: Bool) -> Void,
        @ViewBuilder footerContent: @escaping (_ prepareInput: @escaping () -> VehicleSetupInput?) -> FooterContent
    ) {
        self.isOnboarding = isOnboarding
        self._pendingCreatedVehicleId = pendingCreatedVehicleId
        self.externalNotice = externalNotice
        self.externalError = externalError
        self.onClearExternalMessages = onClearExternalMessages
        self.onCancel = onCancel
        self.onSkip = onSkip
        self.onCompleted = onCompleted
        self.footerContent = footerContent
    }

    private var displayedError: String? {
        externalError ?? inlineError
    }

    private var hasEnabledDrafts: Bool {
        baselineDrafts.contains { $0.isEnabled }
    }

    private var parsedOptionalOdometer: Int64? {
        let trimmed = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Formatting.parseOdometer(trimmed), value >= 0 else {
            return nil
        }
        return value
    }

    private var masterRemindersBinding: Binding<Bool> {
        Binding(
            get: {
                hasEnabledDrafts && baselineDrafts.contains { $0.isEnabled && $0.notificationsEnabled }
            },
            set: { isEnabled in
                OpenDiffHaptics.selection()
                for index in baselineDrafts.indices {
                    baselineDrafts[index].notificationsEnabled = isEnabled
                }
            }
        )
    }

    var body: some View {
        Form {
            if let displayedError {
                Section {
                    Text(displayedError)
                        .foregroundStyle(.red)
                        .font(.subheadline)
                }
            }

            if let externalNotice {
                Section {
                    Label(externalNotice, systemImage: "info.circle.fill")
                        .foregroundStyle(Color.accentColor)
                        .font(.subheadline)
                }
            }

            Section("Badge & Color") {
                VehicleAppearancePicker(
                    icon: $icon,
                    colorHex: $colorHex,
                    focusedField: $focusedField,
                    emojiFocusValue: .emoji
                )
            }

            Section("Vehicle or Equipment") {
                NumericTextField(
                    placeholder: "Year (optional for equipment)",
                    text: $yearText,
                    keyboardType: .numberPad,
                    isFocused: $isYearFocused
                )
                .openDiffNumeric()

                TextField("Make (e.g., Subaru, Honda)", text: $make)
                    .textInputAutocapitalization(.words)
                    .focused($focusedField, equals: .make)

                TextField("Model (e.g., Outback, HRX217)", text: $model)
                    .textInputAutocapitalization(.words)
                    .focused($focusedField, equals: .model)

                NumericTextField(
                    placeholder: "Current Odometer (Optional)",
                    text: $odometerText,
                    keyboardType: .numberPad,
                    isFocused: $isOdometerFocused
                )
                .openDiffNumeric()
            }

            Section("Details (Optional)") {
                TextField("VIN / Serial Number", text: $vin)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .vin)

                TextField("License Plate", text: $licensePlate)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .focused($focusedField, equals: .licensePlate)

                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($focusedField, equals: .notes)
            }

            Section {
                ForEach(baselineDrafts) { draft in
                    HStack(spacing: 12) {
                        Button {
                            clearAllFocus()
                            editingDraft = draft
                        } label: {
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(draft.title)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(draft.isEnabled ? .primary : .secondary)

                                        if draft.isEnabled && !draft.notificationsEnabled {
                                            Image(systemName: "bell.slash")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }

                                    Text(subtitle(for: draft))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .openDiffNumeric()
                                }

                                Spacer(minLength: 8)

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)

                        Toggle(draft.title, isOn: draftEnabledBinding(for: draft.id))
                            .labelsHidden()
                    }
                }

                Toggle("Enable Maintenance Reminders", isOn: masterRemindersBinding)
                    .disabled(!hasEnabledDrafts)
            } header: {
                Text("Baseline Maintenance")
            } footer: {
                Text("Tap any schedule to customize intervals, baseline date, or mileage.")
            }

            Section {
                Button {
                    saveVehicleAndStart()
                } label: {
                    Text(isOnboarding ? "Save Vehicle & Start Tracking" : "Add Vehicle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isSaving)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            footerContent {
                prepareValidatedInput()
            }
        }
        .navigationTitle("Add Vehicle")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(isOnboarding ? "Back" : "Cancel") {
                    clearAllFocus()
                    inlineError = nil
                    onClearExternalMessages()
                    onCancel()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if let onSkip {
                    Button("Skip") {
                        clearAllFocus()
                        onSkip()
                    }
                } else {
                    Button("Save") {
                        saveVehicleAndStart()
                    }
                    .disabled(isSaving)
                }
            }
            ToolbarItem(placement: .keyboard) {
                KeyboardDoneToolbarContent {
                    clearAllFocus()
                }
            }
            .openDiffHideSharedKeyboardBackground()
        }
        .sheet(item: $editingDraft) { draft in
            BaselineMaintenanceDraftEditorSheet(
                draft: draft,
                defaultVehicleOdometer: parsedOptionalOdometer
            ) { updated in
                if let index = baselineDrafts.firstIndex(where: { $0.id == updated.id }) {
                    baselineDrafts[index] = updated
                }
            }
        }
    }

    private func clearAllFocus() {
        focusedField = nil
        isYearFocused = false
        isOdometerFocused = false
        dismissKeyboard()
    }

    private func subtitle(for draft: BaselineMaintenanceDraft) -> String {
        if let customOdom = draft.lastCompletedOdometer {
            return "\(draft.intervalSummary) · Last \(Formatting.odometer(customOdom))"
        }
        return draft.intervalSummary
    }

    private func draftEnabledBinding(for id: String) -> Binding<Bool> {
        Binding(
            get: {
                baselineDrafts.first(where: { $0.id == id })?.isEnabled ?? false
            },
            set: { isEnabled in
                OpenDiffHaptics.selection()
                if let index = baselineDrafts.firstIndex(where: { $0.id == id }) {
                    baselineDrafts[index].isEnabled = isEnabled
                }
            }
        )
    }

    private func prepareValidatedInput() -> VehicleSetupInput? {
        clearAllFocus()
        inlineError = nil
        onClearExternalMessages()

        let trimmedYear = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedYear: Int32?
        if trimmedYear.isEmpty {
            parsedYear = nil
        } else if let value = Int32(trimmedYear) {
            parsedYear = value
        } else {
            inlineError = "Year must be a whole number or left blank."
            isYearFocused = true
            return nil
        }

        let trimmedMake = make.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMake.isEmpty else {
            inlineError = "Enter a vehicle make (e.g., Subaru or Honda)."
            focusedField = .make
            return nil
        }

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            inlineError = "Enter a vehicle model (e.g., Outback or Civic)."
            focusedField = .model
            return nil
        }

        let trimmedOdometer = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedOdom: Int64?
        if trimmedOdometer.isEmpty {
            parsedOdom = nil
        } else if let value = Formatting.parseOdometer(trimmedOdometer), value >= 0 {
            parsedOdom = value
        } else {
            inlineError = "Current odometer must be a non-negative whole number."
            isOdometerFocused = true
            return nil
        }

        for draft in baselineDrafts where draft.isEnabled {
            let trimmedTitle = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedTitle.isEmpty else {
                inlineError = "Each enabled maintenance schedule needs a title."
                return nil
            }
            let hasPositiveMiles = (draft.intervalMiles ?? 0) > 0
            let hasPositiveDays = (draft.intervalDays ?? 0) > 0
            guard hasPositiveMiles || hasPositiveDays else {
                inlineError = "\"\(trimmedTitle)\" needs a positive mile or day interval."
                return nil
            }
        }

        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = trimmedIcon.isEmpty ? OpenDiffClient.defaultVehicleIcon : trimmedIcon
        let resolvedColor = VehicleColorPalette.normalizeHex(colorHex)
        let trimmedVin = vin.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPlate = licensePlate.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        let vehicle = NewVehicle(
            year: parsedYear,
            make: trimmedMake,
            model: trimmedModel,
            licensePlate: trimmedPlate.isEmpty ? nil : trimmedPlate,
            vin: trimmedVin.isEmpty ? nil : trimmedVin,
            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
            icon: resolvedIcon,
            colorHex: resolvedColor
        )

        return VehicleSetupInput(
            newVehicle: vehicle,
            initialOdometer: parsedOdom,
            baselineDrafts: baselineDrafts
        )
    }

    private func saveVehicleAndStart() {
        guard !isSaving else { return }
        clearAllFocus()
        inlineError = nil
        onClearExternalMessages()

        let enabledDrafts = baselineDrafts.filter { $0.isEnabled }
        let shouldRequestReminders = enabledDrafts.contains { $0.notificationsEnabled }

        if let existingId = pendingCreatedVehicleId {
            isSaving = true
            Task { @MainActor in
                await store.selectVehicle(existingId)
                let selected = store.vehicles.first { $0.id == existingId }
                await finalizeSave(
                    vehicle: selected,
                    hasEnabledRules: !enabledDrafts.isEmpty,
                    shouldRequestReminders: shouldRequestReminders
                )
            }
            return
        }

        guard let input = prepareValidatedInput() else { return }

        isSaving = true
        Task { @MainActor in
            do {
                let created = try await store.createVehicleWithOnboardingSetup(
                    input.newVehicle,
                    initialOdometer: input.initialOdometer,
                    baselineDrafts: input.baselineDrafts
                )
                await finalizeSave(
                    vehicle: created,
                    hasEnabledRules: !enabledDrafts.isEmpty,
                    shouldRequestReminders: shouldRequestReminders
                )
            } catch {
                isSaving = false
                inlineError = store.describeError(error)
            }
        }
    }

    private func finalizeSave(
        vehicle: Vehicle?,
        hasEnabledRules: Bool,
        shouldRequestReminders: Bool
    ) async {
        if shouldRequestReminders {
            _ = await MaintenanceNotificationScheduler.shared.requestPermissionIfNeeded()
            await store.syncNotificationsAfterPermissionChange()
        }
        isSaving = false
        OpenDiffHaptics.success()
        onCompleted(vehicle, hasEnabledRules)
    }
}

extension AddVehicleSetupForm where FooterContent == EmptyView {
    init(
        onCancel: @escaping () -> Void,
        onCompleted: @escaping (_ createdVehicle: Vehicle?, _ hasEnabledRules: Bool) -> Void
    ) {
        self.init(
            isOnboarding: false,
            pendingCreatedVehicleId: .constant(nil),
            externalNotice: nil,
            externalError: nil,
            onClearExternalMessages: {},
            onCancel: onCancel,
            onSkip: nil,
            onCompleted: onCompleted
        ) { _ in
            EmptyView()
        }
    }
}

private struct BaselineMaintenanceDraftEditorSheet: View {
    private enum FocusField: Hashable {
        case title
        case description
    }

    @Environment(\.dismiss) private var dismiss

    private let draftId: String
    private let isEnabled: Bool
    private let defaultVehicleOdometer: Int64?
    private let onSave: (BaselineMaintenanceDraft) -> Void

    @State private var title: String
    @State private var description: String
    @State private var intervalMilesText: String
    @State private var intervalDaysText: String
    @State private var lastCompletedOdometerText: String
    @State private var lastCompletedDate: String
    @State private var notificationsEnabled: Bool
    @State private var inlineError: String?
    @State private var isIntervalMilesFocused: Bool = false
    @State private var isIntervalDaysFocused: Bool = false
    @State private var isLastOdometerFocused: Bool = false

    @FocusState private var focusedField: FocusField?

    init(
        draft: BaselineMaintenanceDraft,
        defaultVehicleOdometer: Int64?,
        onSave: @escaping (BaselineMaintenanceDraft) -> Void
    ) {
        self.draftId = draft.id
        self.isEnabled = draft.isEnabled
        self.defaultVehicleOdometer = defaultVehicleOdometer
        self.onSave = onSave
        _title = State(initialValue: draft.title)
        _description = State(initialValue: draft.description)
        _intervalMilesText = State(initialValue: draft.intervalMiles.map(String.init) ?? "")
        _intervalDaysText = State(initialValue: draft.intervalDays.map(String.init) ?? "")
        _lastCompletedOdometerText = State(initialValue: draft.lastCompletedOdometer.map(String.init) ?? "")
        _lastCompletedDate = State(initialValue: draft.lastCompletedDate)
        _notificationsEnabled = State(initialValue: draft.notificationsEnabled)
    }

    private var lastOdometerPlaceholder: String {
        if let defaultVehicleOdometer {
            return Formatting.odometer(defaultVehicleOdometer)
        }
        return "Optional"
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

                Section("Schedule") {
                    TextField("Title (e.g., Engine Oil & Filter)", text: $title)
                        .focused($focusedField, equals: .title)

                    TextField("Description", text: $description, axis: .vertical)
                        .lineLimit(2...4)
                        .focused($focusedField, equals: .description)
                }

                Section("Intervals (At Least One)") {
                    LabeledContent("Mileage Interval (mi)") {
                        NumericTextField(
                            placeholder: "e.g., 5,000",
                            text: $intervalMilesText,
                            keyboardType: .numberPad,
                            textAlignment: .right,
                            isFocused: $isIntervalMilesFocused
                        )
                        .openDiffNumeric()
                    }

                    LabeledContent("Time Interval (days)") {
                        NumericTextField(
                            placeholder: "e.g., 180",
                            text: $intervalDaysText,
                            keyboardType: .numberPad,
                            textAlignment: .right,
                            isFocused: $isIntervalDaysFocused
                        )
                        .openDiffNumeric()
                    }
                }

                Section("Last Completed Baseline") {
                    IsoDatePickerRow(
                        title: "Last Completed Date",
                        isoDate: $lastCompletedDate
                    )

                    LabeledContent("Last Completed Odometer (mi)") {
                        NumericTextField(
                            placeholder: lastOdometerPlaceholder,
                            text: $lastCompletedOdometerText,
                            keyboardType: .numberPad,
                            textAlignment: .right,
                            isFocused: $isLastOdometerFocused
                        )
                        .openDiffNumeric()
                    }
                }

                Section {
                    Toggle("Notifications", isOn: $notificationsEnabled)
                        .onChange(of: notificationsEnabled) { _, _ in
                            OpenDiffHaptics.selection()
                        }
                } header: {
                    Text("Reminders")
                } footer: {
                    Text("Notification permission will be requested when you save the vehicle if reminders are enabled.")
                }
            }
            .navigationTitle("Edit Schedule")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearAllFocus()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                }
                ToolbarItem(placement: .keyboard) {
                    KeyboardDoneToolbarContent {
                        clearAllFocus()
                    }
                }
                .openDiffHideSharedKeyboardBackground()
            }
        }
    }

    private func clearAllFocus() {
        focusedField = nil
        isIntervalMilesFocused = false
        isIntervalDaysFocused = false
        isLastOdometerFocused = false
        dismissKeyboard()
    }

    private func save() {
        clearAllFocus()
        inlineError = nil

        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            inlineError = "Enter a schedule title."
            focusedField = .title
            return
        }

        let trimmedMiles = intervalMilesText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedMiles: Int64?
        if trimmedMiles.isEmpty {
            parsedMiles = nil
        } else if let value = Formatting.parseOdometer(trimmedMiles), value > 0 {
            parsedMiles = value
        } else {
            inlineError = "Interval miles must be a positive whole number."
            isIntervalMilesFocused = true
            return
        }

        let trimmedDays = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedDays: Int64?
        if trimmedDays.isEmpty {
            parsedDays = nil
        } else if let value = Int64(trimmedDays), value > 0 {
            parsedDays = value
        } else {
            inlineError = "Interval days must be a positive whole number."
            isIntervalDaysFocused = true
            return
        }

        guard parsedMiles != nil || parsedDays != nil else {
            inlineError = "Specify at least one positive interval (miles or days)."
            isIntervalMilesFocused = true
            return
        }

        let trimmedLastOdom = lastCompletedOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedLastOdom: Int64?
        if trimmedLastOdom.isEmpty {
            parsedLastOdom = nil
        } else if let value = Formatting.parseOdometer(trimmedLastOdom), value >= 0 {
            parsedLastOdom = value
        } else {
            inlineError = "Last completed odometer must be a non-negative whole number."
            isLastOdometerFocused = true
            return
        }

        let trimmedDate = lastCompletedDate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Formatting.parseIsoDate(trimmedDate) != nil else {
            inlineError = "Choose a valid last completed date."
            return
        }

        let updated = BaselineMaintenanceDraft(
            id: draftId,
            title: trimmedTitle,
            description: description.trimmingCharacters(in: .whitespacesAndNewlines),
            isEnabled: isEnabled,
            intervalMiles: parsedMiles,
            intervalDays: parsedDays,
            lastCompletedOdometer: parsedLastOdom,
            lastCompletedDate: trimmedDate,
            notificationsEnabled: notificationsEnabled
        )
        OpenDiffHaptics.success()
        onSave(updated)
        dismiss()
    }
}
