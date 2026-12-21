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
                HStack(spacing: 12) {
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

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    let vehicleId: Int64
    let existingRule: MaintenanceRule?
    let onLogCompletion: ((MaintenanceEvaluation) -> Void)?

    @State private var name: String
    @State private var intervalOdometerText: String
    @State private var intervalDaysText: String
    @State private var hasLastCompletedDate: Bool
    @State private var lastCompletedDate: String
    @State private var lastCompletedOdometerText: String
    @State private var notes: String
    @State private var notificationsEnabled: Bool
    @State private var countdownDisplay: CountdownDisplay
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isIntervalOdometerFocused: Bool = false
    @State private var isIntervalDaysFocused: Bool = false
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
        _intervalDaysText = State(initialValue: existingRule?.intervalDays.map(String.init) ?? "")
        let existingDate = existingRule?.lastCompletedDate
        _hasLastCompletedDate = State(initialValue: existingDate != nil)
        _lastCompletedDate = State(initialValue: existingDate ?? todayIsoDate())
        _lastCompletedOdometerText = State(initialValue: existingRule?.lastCompletedOdometer.map(String.init) ?? "")
        _notes = State(initialValue: existingRule?.notes ?? "")
        _notificationsEnabled = State(initialValue: existingRule?.notificationsEnabled ?? true)

        let initialDisplay: CountdownDisplay
        if let existingRule {
            switch (existingRule.intervalOdometer != nil, existingRule.intervalDays != nil) {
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

    private var hasValidDaysInterval: Bool {
        let trimmed = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parsed = Int64(trimmed) else {
            return false
        }
        return parsed > 0
    }

    private var isMileageCountdownActive: Bool {
        guard hasValidOdometerInterval else { return false }
        if hasValidDaysInterval {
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
        intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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
        let trimmedDays = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDays.isEmpty else { return nil }
        guard let parsed = Int64(trimmedDays), parsed > 0 else {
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

    private func syncCountdownDisplay(previousBoth: Bool, hasOdometer: Bool, hasDays: Bool) {
        switch (hasOdometer, hasDays) {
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
                            countdownDisplay: countdownDisplay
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
                                    Text("Due on \(dueDate)")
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

                if hasAttemptedSave && isMissingBothIntervals {
                    OpenDiffValidationMessageView(message: "Enter a mileage or time interval")
                }

                if hasValidOdometerInterval && hasValidDaysInterval {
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
                OptionalIsoDatePickerRow(
                    toggleTitle: "Set Last Completed Date",
                    dateTitle: "Last Date",
                    hasDate: $hasLastCompletedDate,
                    isoDate: $lastCompletedDate
                )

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
                previousBoth: oldOdom && hasValidDaysInterval,
                hasOdometer: newOdom,
                hasDays: hasValidDaysInterval
            )
        }
        .onChange(of: hasValidDaysInterval) { oldDays, newDays in
            syncCountdownDisplay(
                previousBoth: hasValidOdometerInterval && oldDays,
                hasOdometer: hasValidOdometerInterval,
                hasDays: newDays
            )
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
        isLastCompletedOdometerFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        let hasValidationFailure = nameValidationError != nil
            || intervalOdometerValidationError != nil
            || intervalDaysValidationError != nil
            || lastCompletedOdometerValidationError != nil

        if hasValidationFailure {
            hasAttemptedSave = true
            if nameValidationError != nil {
                isIntervalOdometerFocused = false
                isIntervalDaysFocused = false
                isLastCompletedOdometerFocused = false
                focusedField = .name
            } else if intervalOdometerValidationError != nil {
                focusedField = nil
                isIntervalDaysFocused = false
                isLastCompletedOdometerFocused = false
                isIntervalOdometerFocused = true
            } else if intervalDaysValidationError != nil {
                focusedField = nil
                isIntervalOdometerFocused = false
                isLastCompletedOdometerFocused = false
                isIntervalDaysFocused = true
            } else {
                focusedField = nil
                isIntervalOdometerFocused = false
                isIntervalDaysFocused = false
                isLastCompletedOdometerFocused = true
            }
            OpenDiffHaptics.warning()
            return
        }

        let trimmedIntervalOdom = intervalOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let intervalOdom: Int64? = trimmedIntervalOdom.isEmpty ? nil : Formatting.parseOdometer(trimmedIntervalOdom)

        let trimmedIntervalDays = intervalDaysText.trimmingCharacters(in: .whitespacesAndNewlines)
        let intervalDays: Int64? = trimmedIntervalDays.isEmpty ? nil : Int64(trimmedIntervalDays)

        let trimmedLastOdom = lastCompletedOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastOdom: Int64? = trimmedLastOdom.isEmpty ? nil : Formatting.parseOdometer(trimmedLastOdom)

        clearFocus()

        let ruleName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDate: String? = hasLastCompletedDate
            ? lastCompletedDate.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
        let isNotificationsEnabled = notificationsEnabled
        let resolvedCountdownDisplay: CountdownDisplay
        switch (intervalOdom != nil, intervalDays != nil) {
        case (true, true):
            resolvedCountdownDisplay = countdownDisplay
        case (true, false):
            resolvedCountdownDisplay = .miles
        case (false, true):
            resolvedCountdownDisplay = .days
        case (false, false):
            resolvedCountdownDisplay = .both
        }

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
                            countdownDisplay: resolvedCountdownDisplay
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
                            countdownDisplay: resolvedCountdownDisplay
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
