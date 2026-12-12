import OpenDiffKit
import SwiftUI
import UserNotifications

private struct RuleSheetItem: Identifiable {
    let rule: MaintenanceRule
    var id: Int64 { rule.id }
}

private struct RuleEvaluationSheetItem: Identifiable {
    let evaluation: MaintenanceEvaluation
    var id: Int64 { evaluation.rule.id }
}

struct MaintenanceView: View {
    @EnvironmentObject private var store: OpenDiffStore
    let onSwitchToGarage: () -> Void

    @State private var isShowingAddRule = false
    @State private var isShowingQuickOdometer = false
    @State private var completingRule: RuleEvaluationSheetItem?
    @State private var pendingEditAfterComplete: RuleSheetItem?
    @State private var editingRule: RuleSheetItem?

    var body: some View {
        NavigationStack {
            Group {
                if let vehicle = store.selectedVehicle {
                    List {
                        Section {
                            Button {
                                OpenDiffHaptics.selection()
                                isShowingQuickOdometer = true
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(Formatting.vehicleTitle(vehicle))
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text(
                                            store.currentOdometer.map { "Odometer: \(Formatting.odometer($0))" }
                                                ?? "Odometer: Not recorded"
                                        )
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                        .animation(.snappy, value: store.currentOdometer)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.footnote.weight(.semibold))
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 2)
                                .contentShape(Rectangle())
                            }
                            .tint(.primary)
                            .accessibilityLabel("Update Odometer")
                        }

                        Section("Maintenance Rules") {
                            if store.maintenanceEvaluations.isEmpty {
                                ContentUnavailableView(
                                    "No Maintenance Rules",
                                    systemImage: "wrench.and.screwdriver",
                                    description: Text("Add recurring mileage or time-based service rules.")
                                )
                            } else {
                                ForEach(store.maintenanceEvaluations, id: \.rule.id) { evaluation in
                                    Button {
                                        OpenDiffHaptics.selection()
                                        completingRule = RuleEvaluationSheetItem(evaluation: evaluation)
                                    } label: {
                                        MaintenanceEvaluationRow(evaluation: evaluation)
                                            .contentShape(Rectangle())
                                    }
                                    .tint(.primary)
                                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                        Button {
                                            OpenDiffHaptics.selection()
                                            completingRule = RuleEvaluationSheetItem(evaluation: evaluation)
                                        } label: {
                                            Label("Complete", systemImage: "checkmark.circle.fill")
                                        }
                                        .tint(.green)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                        Button(role: .destructive) {
                                            Task {
                                                await store.deleteMaintenanceRule(id: evaluation.rule.id)
                                            }
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }

                                        Button {
                                            editingRule = RuleSheetItem(rule: evaluation.rule)
                                        } label: {
                                            Label("Edit", systemImage: "pencil")
                                        }
                                        .tint(.blue)
                                    }
                                    .contextMenu {
                                        Button {
                                            completingRule = RuleEvaluationSheetItem(evaluation: evaluation)
                                        } label: {
                                            Label("Complete Service", systemImage: "checkmark.circle")
                                        }

                                        Button {
                                            editingRule = RuleSheetItem(rule: evaluation.rule)
                                        } label: {
                                            Label("Edit Schedule", systemImage: "pencil")
                                        }

                                        Button(role: .destructive) {
                                            Task {
                                                await store.deleteMaintenanceRule(id: evaluation.rule.id)
                                            }
                                        } label: {
                                            Label("Delete", systemImage: "trash")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                } else {
                    ContentUnavailableView {
                        Label("No Vehicle Selected", systemImage: "car")
                    } description: {
                        Text("Add a vehicle in Garage to track maintenance reminders.")
                    } actions: {
                        Button("Open Garage", action: onSwitchToGarage)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Maintenance")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    VehiclePickerMenu()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.selectedVehicle != nil {
                        Button {
                            isShowingAddRule = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add Rule")
                    }
                }
            }
            .sheet(isPresented: $isShowingQuickOdometer) {
                if let vehicle = store.selectedVehicle {
                    QuickOdometerSheet(vehicle: vehicle)
                }
            }
            .sheet(isPresented: $isShowingAddRule) {
                if let vehicleId = store.selectedVehicleId {
                    MaintenanceRuleEditorSheet(vehicleId: vehicleId, existingRule: nil)
                }
            }
            .sheet(
                item: $completingRule,
                onDismiss: {
                    if let pending = pendingEditAfterComplete {
                        pendingEditAfterComplete = nil
                        editingRule = pending
                    }
                }
            ) { item in
                CompleteMaintenanceSheet(
                    evaluation: item.evaluation,
                    initialOdometer: store.currentOdometer
                ) { rule in
                    pendingEditAfterComplete = RuleSheetItem(rule: rule)
                }
            }
            .sheet(item: $editingRule) { item in
                MaintenanceRuleEditorSheet(vehicleId: item.rule.vehicleId, existingRule: item.rule)
            }
        }
    }
}

private struct MaintenanceEvaluationRow: View {
    let evaluation: MaintenanceEvaluation

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Text(evaluation.rule.name)
                    .font(.headline)
                    .lineLimit(1)

                Image(systemName: evaluation.rule.notificationsEnabled ? "bell.fill" : "bell.slash")
                    .font(.caption)
                    .foregroundStyle(
                        evaluation.rule.notificationsEnabled
                            ? Color.secondary
                            : Color.secondary.opacity(0.55)
                    )
                    .accessibilityLabel(
                        evaluation.rule.notificationsEnabled
                            ? "Notifications enabled"
                            : "Notifications disabled"
                    )

                Spacer()
                DueStatusBadge(status: evaluation.status)
            }

            if evaluation.odometerRemaining != nil || evaluation.daysRemaining != nil {
                HStack(spacing: 16) {
                    if let odomRemaining = evaluation.odometerRemaining {
                        HStack(spacing: 5) {
                            Image(systemName: "gauge")
                            Text(
                                odomRemaining <= 0
                                    ? "Overdue by \(Formatting.odometerMagnitude(odomRemaining))"
                                    : "\(Formatting.odometer(odomRemaining)) left"
                            )
                            .openDiffNumeric()
                        }
                        .font(.subheadline)
                        .foregroundStyle(odomRemaining <= 0 ? .red : .secondary)
                        .lineLimit(1)
                    }

                    if let daysRemaining = evaluation.daysRemaining {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                            Text(
                                daysRemaining <= 0
                                    ? "Overdue by \(daysRemaining == Int64.min ? "\(Int64.max)" : "\(abs(daysRemaining))")d"
                                    : "\(daysRemaining)d left"
                            )
                            .openDiffNumeric()
                        }
                        .font(.subheadline)
                        .foregroundStyle(daysRemaining <= 0 ? .red : .secondary)
                        .lineLimit(1)
                    }
                }
            }

            if evaluation.dueOdometer != nil || evaluation.dueDate != nil {
                HStack(spacing: 12) {
                    if let dueOdometer = evaluation.dueOdometer {
                        Text("Due at \(Formatting.odometer(dueOdometer))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .openDiffNumeric()
                    }
                    if let dueDate = evaluation.dueDate {
                        Text("Due on \(dueDate)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .openDiffNumeric()
                    }
                }
            }

            if let notes = evaluation.rule.notes, !notes.isEmpty {
                Text(notes)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }
}

struct DueStatusBadge: View {
    let status: DueStatus

    private var label: String {
        switch status {
        case .ok:
            return "OK"
        case .dueSoon:
            return "Due Soon"
        case .overdue:
            return "Overdue"
        case .unknown:
            return "Unknown"
        }
    }

    private var color: Color {
        switch status {
        case .ok:
            return .green
        case .dueSoon:
            return .orange
        case .overdue:
            return .red
        case .unknown:
            return .gray
        }
    }

    private var systemImage: String {
        switch status {
        case .ok:
            return "checkmark.circle.fill"
        case .dueSoon:
            return "clock.fill"
        case .overdue:
            return "exclamationmark.triangle.fill"
        case .unknown:
            return "questionmark.circle"
        }
    }

    var body: some View {
        StatusPill(text: label, systemImage: systemImage, color: color)
    }
}

private struct CompleteMaintenanceSheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let evaluation: MaintenanceEvaluation
    let onEditSchedule: (MaintenanceRule) -> Void

    @State private var date: String
    @State private var odometerText: String
    @State private var costText: String = ""
    @State private var notes: String = ""
    @State private var isSaving: Bool = false
    @State private var inlineError: String?
    @State private var isOdometerFocused: Bool = false
    @FocusState private var isNotesFocused: Bool

    init(
        evaluation: MaintenanceEvaluation,
        initialOdometer: Int64?,
        onEditSchedule: @escaping (MaintenanceRule) -> Void
    ) {
        self.evaluation = evaluation
        self.onEditSchedule = onEditSchedule
        _date = State(initialValue: todayIsoDate())
        _odometerText = State(initialValue: initialOdometer.map(String.init) ?? "")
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
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(evaluation.rule.name)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            DueStatusBadge(status: evaluation.status)
                        }

                        if evaluation.odometerRemaining != nil || evaluation.daysRemaining != nil {
                            HStack(spacing: 14) {
                                if let odomRemaining = evaluation.odometerRemaining {
                                    Text(
                                        odomRemaining <= 0
                                            ? "Overdue by \(Formatting.odometerMagnitude(odomRemaining))"
                                            : "\(Formatting.odometer(odomRemaining)) remaining"
                                    )
                                    .foregroundStyle(odomRemaining <= 0 ? .red : .secondary)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                                }
                                if let daysRemaining = evaluation.daysRemaining {
                                    Text(
                                        daysRemaining <= 0
                                            ? "Overdue by \(daysRemaining == Int64.min ? "\(Int64.max)" : "\(abs(daysRemaining))")d"
                                            : "\(daysRemaining)d remaining"
                                    )
                                    .foregroundStyle(daysRemaining <= 0 ? .red : .secondary)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                                }
                            }
                            .font(.subheadline)
                        }

                        if evaluation.dueOdometer != nil || evaluation.dueDate != nil {
                            HStack(spacing: 12) {
                                if let dueOdometer = evaluation.dueOdometer {
                                    Text("Target \(Formatting.odometer(dueOdometer))")
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                                if let dueDate = evaluation.dueDate {
                                    Text("Due \(dueDate)")
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                }

                Section("Service Details") {
                    IsoDatePickerRow(title: "Date", isoDate: $date)

                    LabeledContent("Odometer (mi)") {
                        NumericTextField(
                            placeholder: "Current mileage",
                            text: $odometerText,
                            keyboardType: .numberPad,
                            textAlignment: .right,
                            isFocused: $isOdometerFocused
                        )
                        .openDiffNumeric()
                    }

                    LabeledContent("Cost (Optional)") {
                        NumericTextField(
                            placeholder: "0.00",
                            text: $costText,
                            keyboardType: .decimalPad,
                            textAlignment: .right
                        )
                        .openDiffNumeric()
                    }

                    TextField("Notes (Optional)", text: $notes, axis: .vertical)
                        .lineLimit(2...)
                        .focused($isNotesFocused)
                }

                Section {
                    Button {
                        clearFocus()
                        dismiss()
                        onEditSchedule(evaluation.rule)
                    } label: {
                        Label("Edit Rule Schedule…", systemImage: "slider.horizontal.3")
                    }
                } footer: {
                    Text("Saving logs a service record under Logs → Service History and resets this rule's next due interval.")
                }
            }
            .navigationTitle("Complete Maintenance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearFocus()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .keyboard) {
                    KeyboardDoneToolbarContent {
                        clearFocus()
                    }
                }
                .openDiffHideSharedKeyboardBackground()
            }
        }
    }

    private func clearFocus() {
        isOdometerFocused = false
        isNotesFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        clearFocus()
        inlineError = nil

        guard let odometer = Formatting.parseOdometer(odometerText), odometer >= 0 else {
            inlineError = "Enter a valid odometer reading."
            isOdometerFocused = true
            return
        }

        guard let costCents = Formatting.parseCurrencyToCents(costText), costCents >= 0 else {
            inlineError = "Enter a valid non-negative cost or leave blank."
            return
        }

        let rule = evaluation.rule
        let trimmedDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNotes = trimmedNotes.isEmpty ? nil : trimmedNotes

        isSaving = true
        Task { @MainActor in
            do {
                try await store.completeMaintenanceRule(
                    rule,
                    date: trimmedDate,
                    odometer: odometer,
                    costCents: costCents,
                    notes: resolvedNotes
                )
                OpenDiffHaptics.success()
                dismiss()
            } catch {
                isSaving = false
                inlineError = store.describeError(error)
            }
        }
    }
}

private struct MaintenanceRuleEditorSheet: View {
    private enum FocusField: Hashable {
        case name
        case notes
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let vehicleId: Int64
    let existingRule: MaintenanceRule?

    @State private var name: String
    @State private var intervalOdometerText: String
    @State private var intervalDaysText: String
    @State private var hasLastCompletedDate: Bool
    @State private var lastCompletedDate: String
    @State private var lastCompletedOdometerText: String
    @State private var notes: String
    @State private var notificationsEnabled: Bool
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var isSaving: Bool = false
    @State private var inlineError: String?
    @FocusState private var focusedField: FocusField?

    init(vehicleId: Int64, existingRule: MaintenanceRule?) {
        self.vehicleId = vehicleId
        self.existingRule = existingRule
        _name = State(initialValue: existingRule?.name ?? "")
        _intervalOdometerText = State(initialValue: existingRule?.intervalOdometer.map(String.init) ?? "")
        _intervalDaysText = State(initialValue: existingRule?.intervalDays.map(String.init) ?? "")
        let existingDate = existingRule?.lastCompletedDate
        _hasLastCompletedDate = State(initialValue: existingDate != nil)
        _lastCompletedDate = State(initialValue: existingDate ?? todayIsoDate())
        _lastCompletedOdometerText = State(initialValue: existingRule?.lastCompletedOdometer.map(String.init) ?? "")
        _notes = State(initialValue: existingRule?.notes ?? "")
        _notificationsEnabled = State(initialValue: existingRule?.notificationsEnabled ?? true)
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

                Section("Rule") {
                    TextField("Name (e.g., Oil Change)", text: $name, axis: .vertical)
                        .lineLimit(1...)
                        .focused($focusedField, equals: .name)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...)
                        .focused($focusedField, equals: .notes)
                }

                Section("Intervals (At Least One)") {
                    LabeledContent("Mileage Interval (mi)") {
                        NumericTextField(
                            placeholder: "e.g., 5,000",
                            text: $intervalOdometerText,
                            keyboardType: .numberPad,
                            textAlignment: .right
                        )
                        .openDiffNumeric()
                    }

                    LabeledContent("Time Interval (days)") {
                        NumericTextField(
                            placeholder: "e.g., 180",
                            text: $intervalDaysText,
                            keyboardType: .numberPad,
                            textAlignment: .right
                        )
                        .openDiffNumeric()
                    }
                }

                Section("Last Completed Baseline") {
                    OptionalIsoDatePickerRow(
                        toggleTitle: "Set Last Completed Date",
                        dateTitle: "Last Date",
                        hasDate: $hasLastCompletedDate,
                        isoDate: $lastCompletedDate
                    )

                    LabeledContent("Last Completed Odometer (mi)") {
                        NumericTextField(
                            placeholder: "Optional",
                            text: $lastCompletedOdometerText,
                            keyboardType: .numberPad,
                            textAlignment: .right
                        )
                        .openDiffNumeric()
                    }
                }

                Section {
                    Toggle("Notifications", isOn: $notificationsEnabled)
                        .onChange(of: notificationsEnabled) { _, isEnabled in
                            OpenDiffHaptics.selection()
                            guard isEnabled else { return }
                            Task {
                                notificationStatus = await MaintenanceNotificationScheduler.shared
                                    .requestPermissionIfNeeded()
                                await store.syncNotificationsAfterPermissionChange()
                            }
                        }

                    if notificationsEnabled && notificationStatus == .denied {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                "Notifications are disabled in iOS Settings.",
                                systemImage: "bell.slash.fill"
                            )
                            .font(.caption)
                            .foregroundStyle(.orange)

                            Button("Open Settings") {
                                MaintenanceNotificationScheduler.shared.openSystemNotificationSettings()
                            }
                            .font(.caption.weight(.semibold))
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("Notifications")
                } footer: {
                    Text("Sends calendar alerts 14 days before date-based due dates and immediate alerts when mileage crosses into Due Soon or Overdue.")
                }
            }
            .navigationTitle(existingRule == nil ? "Add Maintenance Rule" : "Edit Maintenance Rule")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                notificationStatus = await MaintenanceNotificationScheduler.shared.authorizationStatus()
            }
            .onChange(of: scenePhase) { _, newPhase in
                guard newPhase == .active else { return }
                Task {
                    notificationStatus = await MaintenanceNotificationScheduler.shared.authorizationStatus()
                    await store.syncNotificationsAfterPermissionChange()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        focusedField = nil
                        dismissKeyboard()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .keyboard) {
                    KeyboardDoneToolbarContent {
                        focusedField = nil
                        dismissKeyboard()
                    }
                }
                .openDiffHideSharedKeyboardBackground()
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        focusedField = nil
        dismissKeyboard()
        inlineError = nil

        let intervalOdom: Int64?
        let trimmedIntervalOdom = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedIntervalOdom.isEmpty {
            intervalOdom = nil
        } else if let parsed = Formatting.parseOdometer(trimmedIntervalOdom) {
            intervalOdom = parsed
        } else {
            inlineError = "Odometer interval must be a whole number."
            return
        }

        let intervalDays: Int64?
        let trimmedIntervalDays = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedIntervalDays.isEmpty {
            intervalDays = nil
        } else if let parsed = Int64(trimmedIntervalDays) {
            intervalDays = parsed
        } else {
            inlineError = "Days interval must be a whole number."
            return
        }

        let lastOdom: Int64?
        let trimmedLastOdom = lastCompletedOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLastOdom.isEmpty {
            lastOdom = nil
        } else if let parsed = Formatting.parseOdometer(trimmedLastOdom) {
            lastOdom = parsed
        } else {
            inlineError = "Last completed odometer must be a whole number."
            return
        }

        let ruleName = name
        let resolvedDate: String? = hasLastCompletedDate
            ? lastCompletedDate.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
        let isNotificationsEnabled = notificationsEnabled

        isSaving = true
        Task { @MainActor in
            do {
                if let existing = existingRule {
                    try await store.updateMaintenanceRule(
                        id: existing.id,
                        input: UpdateMaintenanceRule(
                            name: ruleName,
                            intervalOdometer: intervalOdom,
                            intervalDays: intervalDays,
                            lastCompletedDate: resolvedDate,
                            lastCompletedOdometer: lastOdom,
                            notes: resolvedNotes,
                            notificationsEnabled: isNotificationsEnabled
                        )
                    )
                } else {
                    try await store.createMaintenanceRule(
                        NewMaintenanceRule(
                            vehicleId: vehicleId,
                            name: ruleName,
                            intervalOdometer: intervalOdom,
                            intervalDays: intervalDays,
                            lastCompletedDate: resolvedDate,
                            lastCompletedOdometer: lastOdom,
                            notes: resolvedNotes,
                            notificationsEnabled: isNotificationsEnabled
                        )
                    )
                }
                OpenDiffHaptics.success()
                dismiss()
            } catch {
                isSaving = false
                inlineError = store.describeError(error)
            }
        }
    }
}
