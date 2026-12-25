import OpenDiffKit
import SwiftUI
import UserNotifications

private struct RuleSheetItem: Identifiable, Hashable {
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
    @State private var editingRule: RuleSheetItem?

    var body: some View {
        NavigationStack {
            Group {
                if let vehicle = store.selectedVehicle,
                   let prepared = store.preparedVehicleState {
                    List {
                        Section {
                            Button {
                                OpenDiffHaptics.selection()
                                isShowingQuickOdometer = true
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(prepared.vehicleTitle)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text(
                                            prepared.currentOdometerText.map { "Odometer: \($0)" }
                                                ?? "Odometer: Not recorded"
                                        )
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                        .animation(.snappy, value: prepared.currentOdometerText)

                                        if prepared.currentOdometerText == nil && prepared.hasRulesAwaitingOdometer {
                                            Label("Add odometer for mi", systemImage: "gauge")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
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

                        if prepared.maintenanceRows.isEmpty {
                            Section("Maintenance Rules") {
                                ContentUnavailableView(
                                    "No Maintenance Rules",
                                    systemImage: "wrench.and.screwdriver",
                                    description: Text("Add recurring mileage or time-based service rules.")
                                )
                            }
                        } else {
                            if !prepared.dueMaintenanceRows.isEmpty {
                                Section("Due & Overdue") {
                                    ForEach(prepared.dueMaintenanceRows) { row in
                                        maintenanceRuleRow(row, vehicleId: vehicle.id)
                                    }
                                }
                            }

                            if !prepared.upcomingMaintenanceRows.isEmpty {
                                Section(
                                    prepared.dueMaintenanceRows.isEmpty
                                        ? "Maintenance Rules"
                                        : "Upcoming"
                                ) {
                                    ForEach(prepared.upcomingMaintenanceRows) { row in
                                        maintenanceRuleRow(row, vehicleId: vehicle.id)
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
            .sheet(item: $completingRule) { item in
                CompleteMaintenanceSheet(
                    evaluation: item.evaluation,
                    initialOdometer: store.currentOdometer
                )
            }
            .navigationDestination(item: $editingRule) { item in
                MaintenanceRuleEditorSheet(
                    vehicleId: item.rule.vehicleId,
                    existingRule: item.rule,
                    onLogCompletion: { liveEval in
                        completingRule = RuleEvaluationSheetItem(evaluation: liveEval)
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func maintenanceRuleRow(_ row: PreparedMaintenanceRow, vehicleId: Int64) -> some View {
        NavigationLink {
            if let existingRule = store.maintenanceEvaluation(id: row.id)?.rule {
                MaintenanceRuleEditorSheet(
                    vehicleId: vehicleId,
                    existingRule: existingRule,
                    onLogCompletion: { liveEval in
                        completingRule = RuleEvaluationSheetItem(evaluation: liveEval)
                    }
                )
            }
        } label: {
            MaintenanceEvaluationRow(row: row)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                OpenDiffHaptics.selection()
                if let evaluation = store.maintenanceEvaluation(id: row.id) {
                    completingRule = RuleEvaluationSheetItem(evaluation: evaluation)
                }
            } label: {
                Label("Complete", systemImage: "checkmark.circle.fill")
            }
            .tint(.green)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task {
                    await store.deleteMaintenanceRule(id: row.id)
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }

            Button {
                if let rule = store.maintenanceEvaluation(id: row.id)?.rule {
                    editingRule = RuleSheetItem(rule: rule)
                }
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                if let evaluation = store.maintenanceEvaluation(id: row.id) {
                    completingRule = RuleEvaluationSheetItem(evaluation: evaluation)
                }
            } label: {
                Label("Log Completion", systemImage: "checkmark.circle")
            }

            Button {
                if let rule = store.maintenanceEvaluation(id: row.id)?.rule {
                    editingRule = RuleSheetItem(rule: rule)
                }
            } label: {
                Label("Edit Schedule", systemImage: "pencil")
            }

            Button(role: .destructive) {
                Task {
                    await store.deleteMaintenanceRule(id: row.id)
                }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}

private struct MaintenanceEvaluationRow: View {
    let row: PreparedMaintenanceRow

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 6) {
                Text(row.title)
                    .font(.headline)
                    .lineLimit(1)

                Image(systemName: row.notificationsEnabled ? "bell.fill" : "bell.slash")
                    .font(.caption)
                    .foregroundStyle(
                        row.notificationsEnabled
                            ? Color.secondary
                            : Color.secondary.opacity(0.55)
                    )
                    .accessibilityLabel(
                        row.notificationsEnabled
                            ? "Notifications enabled"
                            : "Notifications disabled"
                    )

                Spacer()
                DueStatusBadge(
                    status: row.status,
                    label: row.statusLabel,
                    systemImage: row.statusSystemImage
                )
            }

            if row.odometerCountdownText != nil || row.isAwaitingOdometer || row.daysCountdownText != nil {
                HStack(spacing: 16) {
                    if let odomCountdown = row.odometerCountdownText {
                        HStack(spacing: 5) {
                            Image(systemName: "gauge")
                            Text(odomCountdown)
                                .openDiffNumeric()
                        }
                        .font(.subheadline)
                        .foregroundStyle(row.odometerIsOverdue ? .red : .secondary)
                        .lineLimit(1)
                    } else if row.isAwaitingOdometer {
                        HStack(spacing: 5) {
                            Image(systemName: "gauge")
                            Text("Add odometer for mi")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }

                    if let daysCountdown = row.daysCountdownText {
                        HStack(spacing: 5) {
                            Image(systemName: "calendar")
                            Text(daysCountdown)
                                .openDiffNumeric()
                        }
                        .font(.subheadline)
                        .foregroundStyle(row.daysIsOverdue ? .red : .secondary)
                        .lineLimit(1)
                    }
                }
            }

            if row.dueOdometerText != nil || row.dueDateText != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        if let dueOdometerText = row.dueOdometerText {
                            Text(dueOdometerText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .openDiffNumeric()
                        }
                        if let dueDateText = row.dueDateText {
                            Text(dueDateText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .openDiffNumeric()
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        if let dueOdometerText = row.dueOdometerText {
                            Text(dueOdometerText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .openDiffNumeric()
                        }
                        if let dueDateText = row.dueDateText {
                            Text(dueDateText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .openDiffNumeric()
                        }
                    }
                }
            }

            if let notes = row.notes {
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
    var label: String? = nil
    var systemImage: String? = nil

    private var resolvedPresentation: (label: String, systemImage: String) {
        if let label, let systemImage {
            return (label, systemImage)
        }
        return PreparedVehicleState.statusPresentation(for: status)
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

    var body: some View {
        let presentation = resolvedPresentation
        StatusPill(text: presentation.label, systemImage: presentation.systemImage, color: color)
    }
}

private struct CompleteMaintenanceSheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let evaluation: MaintenanceEvaluation

    @State private var date: String
    @State private var odometerText: String
    @State private var costText: String = ""
    @State private var notes: String = ""
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isOdometerFocused: Bool = false
    @State private var isCostFocused: Bool = false
    @FocusState private var isNotesFocused: Bool

    init(
        evaluation: MaintenanceEvaluation,
        initialOdometer: Int64?
    ) {
        self.evaluation = evaluation
        _date = State(initialValue: todayIsoDate())
        _odometerText = State(initialValue: initialOdometer.map(String.init) ?? "")
    }

    private var liveEvaluation: MaintenanceEvaluation {
        store.maintenanceEvaluations.first { $0.rule.id == evaluation.rule.id } ?? evaluation
    }

    private var odometerValidationError: String? {
        let trimmed = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Required"
        }
        guard let odometer = Formatting.parseOdometer(trimmed), odometer >= 0 else {
            return "Enter a valid whole number"
        }
        return nil
    }

    private var costValidationError: String? {
        let trimmed = costText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let costCents = Formatting.parseCurrencyToCents(trimmed), costCents >= 0 else {
            return "Enter a valid amount (e.g., 85.00)"
        }
        return nil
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
                    let current = liveEvaluation
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(current.rule.name)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            DueStatusBadge(status: current.status)
                        }

                        let countdown = Formatting.visibleCountdownMetrics(for: current)
                        if !countdown.isEmpty {
                            HStack(spacing: 14) {
                                if let odomRemaining = countdown.odometerRemaining {
                                    Text(Formatting.maintenanceOdometerCountdown(odomRemaining))
                                        .foregroundStyle(odomRemaining <= 0 ? .red : .secondary)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                                if let daysRemaining = countdown.daysRemaining {
                                    Text(Formatting.maintenanceDaysCountdown(daysRemaining))
                                        .foregroundStyle(daysRemaining <= 0 ? .red : .secondary)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                            }
                            .font(.subheadline)
                        }

                        if current.dueOdometer != nil || current.dueDate != nil {
                            HStack(spacing: 12) {
                                if let dueOdometer = current.dueOdometer {
                                    Text("Target \(Formatting.odometer(dueOdometer))")
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                                if let dueDate = current.dueDate {
                                    Text("Due \(Formatting.shortDisplayDate(fromIsoDate: dueDate))")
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

                Section {
                    IsoDatePickerRow(title: "Date", isoDate: $date)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Odometer (mi)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        NumericTextField(
                            placeholder: "Required",
                            text: $odometerText,
                            keyboardType: .numberPad,
                            isFocused: $isOdometerFocused
                        )
                        .openDiffNumeric()
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && odometerValidationError != nil,
                        message: odometerValidationError
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Cost (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        NumericTextField(
                            placeholder: "0.00",
                            text: $costText,
                            keyboardType: .decimalPad,
                            isFocused: $isCostFocused
                        )
                        .openDiffNumeric()
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && costValidationError != nil,
                        message: costValidationError
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Add optional service notes", text: $notes, axis: .vertical)
                            .lineLimit(2...)
                            .focused($isNotesFocused)
                    }
                } header: {
                    Text("Service Details")
                } footer: {
                    Text("Saving logs a service record under Logs → Service History and resets this rule's next due interval.")
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle("Log Completion")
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
            }
        }
    }

    private func clearFocus() {
        isOdometerFocused = false
        isCostFocused = false
        isNotesFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        if odometerValidationError != nil || costValidationError != nil {
            hasAttemptedSave = true
            isNotesFocused = false
            if odometerValidationError != nil {
                isCostFocused = false
                isOdometerFocused = true
            } else {
                isOdometerFocused = false
                isCostFocused = true
            }
            OpenDiffHaptics.warning()
            return
        }

        guard let odometer = Formatting.parseOdometer(odometerText), odometer >= 0,
              let costCents = Formatting.parseCurrencyToCents(costText), costCents >= 0 else {
            hasAttemptedSave = true
            OpenDiffHaptics.warning()
            return
        }

        clearFocus()

        let rule = liveEvaluation.rule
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
                OpenDiffHaptics.error()
            }
        }
    }
}

private struct MaintenanceRuleEditorSheet: View {
    private enum FocusField: Hashable {
        case name
        case notes
    }

    private enum TimeScheduleMode: String, CaseIterable, Hashable {
        case none = "None"
        case rolling = "Days"
        case calendar = "Calendar"
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let vehicleId: Int64
    let existingRule: MaintenanceRule?
    let onLogCompletion: ((MaintenanceEvaluation) -> Void)?

    @State private var name: String
    @State private var intervalOdometerText: String
    @State private var timeScheduleMode: TimeScheduleMode
    @State private var intervalDaysText: String
    @State private var calendarValueText: String
    @State private var calendarUnit: CalendarIntervalUnit
    @State private var calendarAnchorDate: String
    @State private var hasLastCompletedDate: Bool
    @State private var lastCompletedDate: String
    @State private var lastCompletedOdometerText: String
    @State private var notes: String
    @State private var notificationsEnabled: Bool
    @State private var reminderLeadDays: Int64
    @State private var didManuallySelectReminderLeadDays: Bool
    @State private var countdownDisplay: CountdownDisplay
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isIntervalOdometerFocused: Bool = false
    @State private var isIntervalDaysFocused: Bool = false
    @State private var isCalendarValueFocused: Bool = false
    @State private var isLastCompletedOdometerFocused: Bool = false
    @FocusState private var focusedField: FocusField?

    init(
        vehicleId: Int64,
        existingRule: MaintenanceRule?,
        onLogCompletion: ((MaintenanceEvaluation) -> Void)? = nil
    ) {
        self.vehicleId = vehicleId
        self.existingRule = existingRule
        self.onLogCompletion = onLogCompletion
        _name = State(initialValue: existingRule?.name ?? "")
        _intervalOdometerText = State(initialValue: existingRule?.intervalOdometer.map(String.init) ?? "")

        let initialMode: TimeScheduleMode
        if let existingRule {
            if existingRule.hasCalendarSchedule {
                initialMode = .calendar
            } else if existingRule.intervalDays != nil {
                initialMode = .rolling
            } else {
                initialMode = .none
            }
        } else {
            initialMode = .rolling
        }
        _timeScheduleMode = State(initialValue: initialMode)
        _intervalDaysText = State(initialValue: existingRule?.intervalDays.map(String.init) ?? "")
        _calendarValueText = State(initialValue: existingRule?.calendarIntervalValue.map(String.init) ?? "1")
        _calendarUnit = State(initialValue: existingRule?.calendarIntervalUnit ?? .weeks)
        _calendarAnchorDate = State(initialValue: existingRule?.calendarAnchorDate ?? todayIsoDate())

        let existingDate = existingRule?.lastCompletedDate
        _hasLastCompletedDate = State(initialValue: existingDate != nil)
        _lastCompletedDate = State(initialValue: existingDate ?? todayIsoDate())
        _lastCompletedOdometerText = State(initialValue: existingRule?.lastCompletedOdometer.map(String.init) ?? "")
        _notes = State(initialValue: existingRule?.notes ?? "")
        _notificationsEnabled = State(initialValue: existingRule?.notificationsEnabled ?? true)
        _reminderLeadDays = State(initialValue: existingRule?.reminderLeadDays ?? 14)
        _didManuallySelectReminderLeadDays = State(initialValue: existingRule?.reminderLeadDays != nil)

        let initialDisplay: CountdownDisplay
        if let existingRule {
            let hasTime = existingRule.intervalDays != nil || existingRule.hasCalendarSchedule
            switch (existingRule.intervalOdometer != nil, hasTime) {
            case (true, true):
                initialDisplay = existingRule.countdownDisplay
            case (true, false):
                initialDisplay = .miles
            case (false, true):
                initialDisplay = .days
            case (false, false):
                initialDisplay = .both
            }
        } else {
            initialDisplay = .both
        }
        _countdownDisplay = State(initialValue: initialDisplay)
    }

    private var liveEvaluation: MaintenanceEvaluation? {
        guard let existingRule else { return nil }
        return store.maintenanceEvaluation(id: existingRule.id)
    }

    private var hasValidOdometerInterval: Bool {
        let trimmed = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Formatting.parseOdometer(trimmed) else {
            return false
        }
        return parsed > 0
    }

    private var parsedRollingDaysInterval: Int64? {
        guard timeScheduleMode == .rolling else { return nil }
        let trimmed = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int64(trimmed), parsed > 0 else {
            return nil
        }
        return parsed
    }

    private var parsedCalendarIntervalValue: Int64? {
        guard timeScheduleMode == .calendar else { return nil }
        let trimmed = calendarValueText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int64(trimmed), parsed > 0 else {
            return nil
        }
        return parsed
    }

    private var hasValidTimeSchedule: Bool {
        switch timeScheduleMode {
        case .none:
            return false
        case .rolling:
            return parsedRollingDaysInterval != nil
        case .calendar:
            return parsedCalendarIntervalValue != nil
                && Formatting.parseIsoDate(calendarAnchorDate) != nil
        }
    }

    private var approximateActiveCycleDays: Int64? {
        switch timeScheduleMode {
        case .none:
            return nil
        case .rolling:
            return parsedRollingDaysInterval
        case .calendar:
            guard let value = parsedCalendarIntervalValue else { return nil }
            return Formatting.approximateCalendarIntervalDays(value: value, unit: calendarUnit)
        }
    }

    private var calendarPreviewCaption: String? {
        guard timeScheduleMode == .calendar,
              let value = parsedCalendarIntervalValue else {
            return nil
        }
        return Formatting.calendarSchedulePreview(
            anchorDate: calendarAnchorDate,
            value: value,
            unit: calendarUnit
        )
    }

    private var reminderLeadDaysBinding: Binding<Int64> {
        Binding(
            get: { reminderLeadDays },
            set: { newValue in
                reminderLeadDays = newValue
                didManuallySelectReminderLeadDays = true
                OpenDiffHaptics.selection()
            }
        )
    }

    private var isMileageCountdownActive: Bool {
        guard hasValidOdometerInterval else { return false }
        if hasValidTimeSchedule {
            return countdownDisplay == .both || countdownDisplay == .miles
        }
        return true
    }

    private var showsMissingOdometerMileageHint: Bool {
        store.currentOdometer == nil && isMileageCountdownActive
    }

    private var nameValidationError: String? {
        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
    }

    private var isMissingBothIntervals: Bool {
        let odomEmpty = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch timeScheduleMode {
        case .none:
            return odomEmpty
        case .rolling:
            return odomEmpty && intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .calendar:
            return false
        }
    }

    private var intervalOdometerFormatError: String? {
        let trimmedOdom = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOdom.isEmpty else { return nil }
        guard let parsed = Formatting.parseOdometer(trimmedOdom), parsed > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var intervalDaysFormatError: String? {
        guard timeScheduleMode == .rolling else { return nil }
        let trimmedDays = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDays.isEmpty else { return nil }
        guard let parsed = Int64(trimmedDays), parsed > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var calendarValueValidationError: String? {
        guard timeScheduleMode == .calendar else { return nil }
        let trimmed = calendarValueText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Required"
        }
        guard let parsed = Int64(trimmed), parsed > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var intervalOdometerValidationError: String? {
        intervalOdometerFormatError ?? (isMissingBothIntervals ? "Enter a mileage or time interval" : nil)
    }

    private var intervalDaysValidationError: String? {
        intervalDaysFormatError ?? (isMissingBothIntervals ? "Enter a mileage or time interval" : nil)
    }

    private var lastCompletedOdometerValidationError: String? {
        let trimmed = lastCompletedOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = Formatting.parseOdometer(trimmed), parsed >= 0 else {
            return "Enter a valid whole number"
        }
        return nil
    }

    private func syncCountdownDisplay(previousBoth: Bool, hasOdometer: Bool, hasTime: Bool) {
        switch (hasOdometer, hasTime) {
        case (true, false):
            countdownDisplay = .miles
        case (false, true):
            countdownDisplay = .days
        case (true, true):
            if !previousBoth {
                countdownDisplay = .both
            }
        case (false, false):
            countdownDisplay = .both
        }
    }

    private func autoAdjustReminderLeadDaysIfNeeded() {
        guard !didManuallySelectReminderLeadDays else { return }
        reminderLeadDays = Formatting.defaultReminderLeadDays(
            forApproximateIntervalDays: approximateActiveCycleDays
        )
    }

    var body: some View {
        if existingRule == nil {
            NavigationStack {
                editorForm
            }
        } else {
            editorForm
        }
    }

    private var editorForm: some View {
        Form {
            if let inlineError {
                Section {
                    Text(inlineError)
                        .foregroundStyle(.red)
                        .font(.subheadline)
                }
            }

            if let liveEvaluation, let onLogCompletion {
                Section("Status") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(liveEvaluation.rule.name)
                                .font(.headline)
                                .lineLimit(1)
                            Spacer()
                            DueStatusBadge(status: liveEvaluation.status)
                        }

                        let previewRule = MaintenanceRule(
                            id: liveEvaluation.rule.id,
                            vehicleId: liveEvaluation.rule.vehicleId,
                            name: liveEvaluation.rule.name,
                            intervalOdometer: liveEvaluation.rule.intervalOdometer,
                            intervalDays: liveEvaluation.rule.intervalDays,
                            lastCompletedDate: liveEvaluation.rule.lastCompletedDate,
                            lastCompletedOdometer: liveEvaluation.rule.lastCompletedOdometer,
                            notes: liveEvaluation.rule.notes,
                            notificationsEnabled: liveEvaluation.rule.notificationsEnabled,
                            countdownDisplay: countdownDisplay,
                            calendarIntervalValue: liveEvaluation.rule.calendarIntervalValue,
                            calendarIntervalUnit: liveEvaluation.rule.calendarIntervalUnit,
                            calendarAnchorDate: liveEvaluation.rule.calendarAnchorDate,
                            reminderLeadDays: liveEvaluation.rule.reminderLeadDays
                        )
                        let previewEvaluation = MaintenanceEvaluation(
                            rule: previewRule,
                            status: liveEvaluation.status,
                            dueOdometer: liveEvaluation.dueOdometer,
                            odometerRemaining: liveEvaluation.odometerRemaining,
                            dueDate: liveEvaluation.dueDate,
                            daysRemaining: liveEvaluation.daysRemaining
                        )
                        let countdown = Formatting.visibleCountdownMetrics(for: previewEvaluation)
                        if !countdown.isEmpty {
                            HStack(spacing: 16) {
                                if let odomRemaining = countdown.odometerRemaining {
                                    HStack(spacing: 5) {
                                        Image(systemName: "gauge")
                                        Text(Formatting.maintenanceOdometerCountdown(odomRemaining))
                                            .openDiffNumeric()
                                    }
                                    .foregroundStyle(odomRemaining <= 0 ? .red : .secondary)
                                    .lineLimit(1)
                                }
                                if let daysRemaining = countdown.daysRemaining {
                                    HStack(spacing: 5) {
                                        Image(systemName: "calendar")
                                        Text(Formatting.maintenanceDaysCountdown(daysRemaining))
                                            .openDiffNumeric()
                                    }
                                    .foregroundStyle(daysRemaining <= 0 ? .red : .secondary)
                                    .lineLimit(1)
                                }
                            }
                            .font(.subheadline)
                        }

                        if liveEvaluation.dueOdometer != nil || liveEvaluation.dueDate != nil {
                            HStack(spacing: 12) {
                                if let dueOdometer = liveEvaluation.dueOdometer {
                                    Text("Due at \(Formatting.odometer(dueOdometer))")
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                                if let dueDate = liveEvaluation.dueDate {
                                    Text("Due \(Formatting.shortDisplayDate(fromIsoDate: dueDate))")
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 2)

                    Button {
                        clearFocus()
                        OpenDiffHaptics.selection()
                        onLogCompletion(liveEvaluation)
                    } label: {
                        Label("Log Completion", systemImage: "checkmark.circle.fill")
                            .fontWeight(.semibold)
                    }
                }
            }

            Section("Rule") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Rule Name")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("e.g., Oil Change", text: $name, axis: .vertical)
                        .lineLimit(1...)
                        .focused($focusedField, equals: .name)
                }
                .openDiffValidationHighlight(
                    isInvalid: hasAttemptedSave && nameValidationError != nil,
                    message: nameValidationError
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Notes (Optional)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Add interval or fluid notes", text: $notes, axis: .vertical)
                        .lineLimit(2...)
                        .focused($focusedField, equals: .notes)
                }
            }

            Section("Intervals (At Least One)") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Mileage Interval (mi)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NumericTextField(
                        placeholder: "e.g., 5,000",
                        text: $intervalOdometerText,
                        keyboardType: .numberPad,
                        isFocused: $isIntervalOdometerFocused
                    )
                    .openDiffNumeric()
                }
                .openDiffValidationHighlight(
                    isInvalid: hasAttemptedSave && (isMissingBothIntervals || intervalOdometerFormatError != nil),
                    message: intervalOdometerFormatError
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("Time Schedule")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Time Schedule", selection: $timeScheduleMode) {
                        ForEach(TimeScheduleMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 2)

                switch timeScheduleMode {
                case .none:
                    EmptyView()
                case .rolling:
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Time Interval (days)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        NumericTextField(
                            placeholder: "e.g., 180",
                            text: $intervalDaysText,
                            keyboardType: .numberPad,
                            isFocused: $isIntervalDaysFocused
                        )
                        .openDiffNumeric()
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && (isMissingBothIntervals || intervalDaysFormatError != nil),
                        message: intervalDaysFormatError
                    )
                case .calendar:
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Repeat Every")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 12) {
                            NumericTextField(
                                placeholder: "1",
                                text: $calendarValueText,
                                keyboardType: .numberPad,
                                isFocused: $isCalendarValueFocused
                            )
                            .openDiffNumeric()
                            .frame(maxWidth: 110)

                            Spacer(minLength: 8)

                            Picker("Unit", selection: $calendarUnit) {
                                ForEach(CalendarIntervalUnit.allCases, id: \.self) { unit in
                                    Text(
                                        Formatting.calendarUnitTitle(
                                            unit,
                                            plural: parsedCalendarIntervalValue != 1
                                        )
                                    )
                                    .tag(unit)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        }
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && calendarValueValidationError != nil,
                        message: calendarValueValidationError
                    )

                    IsoDatePickerRow(
                        title: "Start / Next Due Date",
                        isoDate: $calendarAnchorDate
                    )

                    if let preview = calendarPreviewCaption {
                        OpenDiffValidationMessageView(
                            message: preview,
                            systemImage: "calendar",
                            color: .secondary
                        )
                    }
                }

                if hasAttemptedSave && isMissingBothIntervals {
                    OpenDiffValidationMessageView(message: "Enter a mileage or time interval")
                }

                if hasValidOdometerInterval && hasValidTimeSchedule {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Countdown Display")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Picker("Countdown Display", selection: $countdownDisplay) {
                            Text("Both").tag(CountdownDisplay.both)
                            Text("Miles").tag(CountdownDisplay.miles)
                            Text("Days").tag(CountdownDisplay.days)
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                }

                if showsMissingOdometerMileageHint {
                    OpenDiffValidationMessageView(
                        message: "Record an odometer reading for this vehicle before a mileage countdown will appear.",
                        systemImage: "gauge",
                        color: .secondary
                    )
                }
            }

            Section("Last Completed Baseline (Optional)") {
                if timeScheduleMode != .calendar {
                    OptionalIsoDatePickerRow(
                        toggleTitle: "Set Last Completed Date",
                        dateTitle: "Last Date",
                        hasDate: $hasLastCompletedDate,
                        isoDate: $lastCompletedDate
                    )
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text("Last Completed Odometer (mi)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    NumericTextField(
                        placeholder: "Optional",
                        text: $lastCompletedOdometerText,
                        keyboardType: .numberPad,
                        isFocused: $isLastCompletedOdometerFocused
                    )
                    .openDiffNumeric()
                }
                .openDiffValidationHighlight(
                    isInvalid: hasAttemptedSave && lastCompletedOdometerValidationError != nil,
                    message: lastCompletedOdometerValidationError
                )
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

                if notificationsEnabled {
                    Picker("Alert Timing", selection: reminderLeadDaysBinding) {
                        ForEach(Formatting.allowedReminderLeadDays, id: \.self) { leadDays in
                            Text(Formatting.reminderLeadDaysTitle(leadDays))
                                .tag(leadDays)
                        }
                    }
                    .pickerStyle(.menu)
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
                Text(
                    "Sends calendar alerts \(Formatting.reminderLeadDaysFooterPhrase(reminderLeadDays)) and immediate alerts when mileage crosses into Due Soon or Overdue."
                )
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .openDiffDismissKeyboardOnTap()
        .navigationTitle(existingRule == nil ? "Add Maintenance Rule" : "Edit Maintenance Rule")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(existingRule == nil ? .automatic : .hidden, for: .tabBar)
        .onAppear {
            dismissKeyboard()
        }
        .onChange(of: hasValidOdometerInterval) { oldOdom, newOdom in
            syncCountdownDisplay(
                previousBoth: oldOdom && hasValidTimeSchedule,
                hasOdometer: newOdom,
                hasTime: hasValidTimeSchedule
            )
        }
        .onChange(of: hasValidTimeSchedule) { oldTime, newTime in
            syncCountdownDisplay(
                previousBoth: hasValidOdometerInterval && oldTime,
                hasOdometer: hasValidOdometerInterval,
                hasTime: newTime
            )
        }
        .onChange(of: approximateActiveCycleDays) { _, _ in
            autoAdjustReminderLeadDaysIfNeeded()
        }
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
        .onChange(of: liveEvaluation?.rule) { _, updatedRule in
            guard let updatedRule else { return }
            lastCompletedOdometerText = updatedRule.lastCompletedOdometer.map(String.init) ?? ""
            if let updatedDate = updatedRule.lastCompletedDate {
                hasLastCompletedDate = true
                lastCompletedDate = updatedDate
            } else {
                hasLastCompletedDate = false
            }
            if let updatedAnchor = updatedRule.calendarAnchorDate {
                calendarAnchorDate = updatedAnchor
            }
        }
        .toolbar {
            if existingRule == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        clearFocus()
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(isSaving)
            }
        }
    }

    private func clearFocus() {
        focusedField = nil
        isIntervalOdometerFocused = false
        isIntervalDaysFocused = false
        isCalendarValueFocused = false
        isLastCompletedOdometerFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        let hasValidationFailure = nameValidationError != nil
            || intervalOdometerValidationError != nil
            || intervalDaysValidationError != nil
            || calendarValueValidationError != nil
            || lastCompletedOdometerValidationError != nil

        if hasValidationFailure {
            hasAttemptedSave = true
            if nameValidationError != nil {
                isIntervalOdometerFocused = false
                isIntervalDaysFocused = false
                isCalendarValueFocused = false
                isLastCompletedOdometerFocused = false
                focusedField = .name
            } else if intervalOdometerValidationError != nil {
                focusedField = nil
                isIntervalDaysFocused = false
                isCalendarValueFocused = false
                isLastCompletedOdometerFocused = false
                isIntervalOdometerFocused = true
            } else if intervalDaysValidationError != nil {
                focusedField = nil
                isIntervalOdometerFocused = false
                isCalendarValueFocused = false
                isLastCompletedOdometerFocused = false
                isIntervalDaysFocused = true
            } else if calendarValueValidationError != nil {
                focusedField = nil
                isIntervalOdometerFocused = false
                isIntervalDaysFocused = false
                isLastCompletedOdometerFocused = false
                isCalendarValueFocused = true
            } else {
                focusedField = nil
                isIntervalOdometerFocused = false
                isIntervalDaysFocused = false
                isCalendarValueFocused = false
                isLastCompletedOdometerFocused = true
            }
            OpenDiffHaptics.warning()
            return
        }

        let trimmedIntervalOdom = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let intervalOdom: Int64? = trimmedIntervalOdom.isEmpty ? nil : Formatting.parseOdometer(trimmedIntervalOdom)

        let intervalDays: Int64?
        let calendarValue: Int64?
        let resolvedCalendarUnit: CalendarIntervalUnit?
        let resolvedCalendarAnchor: String?
        switch timeScheduleMode {
        case .none:
            intervalDays = nil
            calendarValue = nil
            resolvedCalendarUnit = nil
            resolvedCalendarAnchor = nil
        case .rolling:
            intervalDays = parsedRollingDaysInterval
            calendarValue = nil
            resolvedCalendarUnit = nil
            resolvedCalendarAnchor = nil
        case .calendar:
            intervalDays = nil
            calendarValue = parsedCalendarIntervalValue
            resolvedCalendarUnit = calendarUnit
            resolvedCalendarAnchor = calendarAnchorDate.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let trimmedLastOdom = lastCompletedOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastOdom: Int64? = trimmedLastOdom.isEmpty ? nil : Formatting.parseOdometer(trimmedLastOdom)

        clearFocus()

        let ruleName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDate: String?
        if timeScheduleMode == .calendar {
            resolvedDate = existingRule?.lastCompletedDate
        } else {
            resolvedDate = hasLastCompletedDate
                ? lastCompletedDate.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil
        }
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
        let isNotificationsEnabled = notificationsEnabled
        let hasTime = intervalDays != nil || calendarValue != nil
        let resolvedCountdownDisplay: CountdownDisplay
        switch (intervalOdom != nil, hasTime) {
        case (true, true):
            resolvedCountdownDisplay = countdownDisplay
        case (true, false):
            resolvedCountdownDisplay = .miles
        case (false, true):
            resolvedCountdownDisplay = .days
        case (false, false):
            resolvedCountdownDisplay = .both
        }
        let resolvedReminderLeadDays: Int64? = reminderLeadDays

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
                            notificationsEnabled: isNotificationsEnabled,
                            countdownDisplay: resolvedCountdownDisplay,
                            calendarIntervalValue: calendarValue,
                            calendarIntervalUnit: resolvedCalendarUnit,
                            calendarAnchorDate: resolvedCalendarAnchor,
                            reminderLeadDays: resolvedReminderLeadDays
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
                            notificationsEnabled: isNotificationsEnabled,
                            countdownDisplay: resolvedCountdownDisplay,
                            calendarIntervalValue: calendarValue,
                            calendarIntervalUnit: resolvedCalendarUnit,
                            calendarAnchorDate: resolvedCalendarAnchor,
                            reminderLeadDays: resolvedReminderLeadDays
                        )
                    )
                }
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
