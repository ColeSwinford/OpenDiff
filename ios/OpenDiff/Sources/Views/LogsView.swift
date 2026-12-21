import OpenDiffKit
import SwiftUI

private enum LogMode: String, CaseIterable, Identifiable {
    case service = "Service & Repairs"
    case odometer = "Odometer"

    var id: String { rawValue }
}

private enum ServiceKindFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case service = "Service"
    case repairs = "Repairs"

    var id: String { rawValue }
}

private struct ServiceRecordSheetItem: Identifiable {
    let record: ServiceRecord
    var id: Int64 { record.id }
}

private struct OdometerEntrySheetItem: Identifiable {
    let entry: OdometerEntry
    var id: Int64 { entry.id }
}

struct LogsView: View {
    @EnvironmentObject private var store: OpenDiffStore
    let onSwitchToGarage: () -> Void

    @State private var mode: LogMode = .service
    @State private var serviceFilter: ServiceKindFilter = .all
    @State private var isShowingAddService = false
    @State private var isShowingQuickOdometer = false
    @State private var editingServiceRecord: ServiceRecordSheetItem?
    @State private var editingOdometerEntry: OdometerEntrySheetItem?

    private func filteredServiceRows(from prepared: PreparedVehicleState) -> [PreparedServiceRow] {
        switch serviceFilter {
        case .all:
            return prepared.serviceRows
        case .service:
            return prepared.serviceOnlyRows
        case .repairs:
            return prepared.repairOnlyRows
        }
    }

    private var serviceSectionTitle: String {
        switch serviceFilter {
        case .all:
            return "Service & Repair History"
        case .service:
            return "Service History"
        case .repairs:
            return "Repair History"
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let prepared = store.preparedVehicleState {
                    VStack(spacing: 0) {
                        Picker("Log Type", selection: $mode) {
                            ForEach(LogMode.allCases) { item in
                                Text(item.rawValue).tag(item)
                            }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.vertical, 10)

                        List {
                            Section {
                                Button {
                                    OpenDiffHaptics.selection()
                                    isShowingQuickOdometer = true
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Current Odometer")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                            Text(prepared.currentOdometerText ?? "Not recorded")
                                                .font(.headline)
                                                .lineLimit(1)
                                                .openDiffNumeric()
                                                .animation(.snappy, value: prepared.currentOdometerText)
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

                            switch mode {
                            case .service:
                                serviceSection(prepared: prepared)
                            case .odometer:
                                odometerSection(prepared: prepared)
                            }
                        }
                        .listStyle(.insetGrouped)
                    }
                } else {
                    ContentUnavailableView {
                        Label("No Vehicle Selected", systemImage: "list.bullet.clipboard")
                    } description: {
                        Text("Select or add a vehicle in Garage to view service, repair, and odometer logs.")
                    } actions: {
                        Button("Open Garage", action: onSwitchToGarage)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Logs")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    VehiclePickerMenu()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.selectedVehicle != nil {
                        if mode == .service {
                            Menu {
                                Picker("Filter", selection: $serviceFilter) {
                                    ForEach(ServiceKindFilter.allCases) { option in
                                        Text(option.rawValue).tag(option)
                                    }
                                }
                            } label: {
                                if serviceFilter == .all {
                                    Image(systemName: "line.3.horizontal.decrease.circle")
                                        .foregroundStyle(.primary)
                                } else {
                                    Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, .blue)
                                }
                            }
                            .accessibilityLabel("Filter Service and Repairs")
                            .accessibilityValue(serviceFilter.rawValue)
                        }

                        Button {
                            switch mode {
                            case .service:
                                isShowingAddService = true
                            case .odometer:
                                isShowingQuickOdometer = true
                            }
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel(mode == .service ? "Add Service or Repair" : "Update Odometer")
                    }
                }
            }
            .sheet(isPresented: $isShowingAddService) {
                if let vehicleId = store.selectedVehicleId {
                    ServiceRecordEditorSheet(
                        vehicleId: vehicleId,
                        existingRecord: nil,
                        initialKind: serviceFilter == .repairs ? .repair : .service
                    )
                }
            }
            .sheet(item: $editingServiceRecord) { item in
                ServiceRecordEditorSheet(
                    vehicleId: item.record.vehicleId,
                    existingRecord: item.record,
                    initialKind: item.record.kind
                )
            }
            .sheet(isPresented: $isShowingQuickOdometer) {
                if let vehicle = store.selectedVehicle {
                    QuickOdometerSheet(vehicle: vehicle)
                }
            }
            .sheet(item: $editingOdometerEntry) { item in
                EditOdometerEntrySheet(entry: item.entry)
            }
        }
    }

    @ViewBuilder
    private func serviceSection(prepared: PreparedVehicleState) -> some View {
        let rows = filteredServiceRows(from: prepared)
        Section(serviceSectionTitle) {
            if prepared.serviceRows.isEmpty {
                ContentUnavailableView(
                    "No Service or Repair Records",
                    systemImage: "wrench",
                    description: Text("Tap + to log maintenance, repairs, or inspections.")
                )
            } else if rows.isEmpty {
                ContentUnavailableView {
                    Label("No \(serviceFilter.rawValue) Records", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("No logged \(serviceFilter == .service ? "service" : "repair") records match the active filter.")
                } actions: {
                    Button("Show All Records") {
                        OpenDiffHaptics.selection()
                        serviceFilter = .all
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else {
                ForEach(rows) { row in
                    Button {
                        if let record = store.serviceRecord(id: row.id) {
                            editingServiceRecord = ServiceRecordSheetItem(record: record)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(row.descriptionText)
                                    .font(.headline)
                                    .lineLimit(1)
                                Spacer()
                                Text(row.costText)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .openDiffNumeric()
                            }

                            HStack(spacing: 6) {
                                HStack(spacing: 4) {
                                    Image(systemName: row.kindSystemImage)
                                        .font(.caption)
                                    Text(row.metadataDateText)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                                .layoutPriority(2)

                                Text("·")
                                    .layoutPriority(2)

                                Text(row.odometerText)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                                    .layoutPriority(1)

                                if let category = row.categoryText {
                                    Text("· \(category)")
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                            .font(.footnote)
                            .foregroundStyle(.secondary)

                            if let notes = row.notes {
                                Text(notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteServiceRecord(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            if let record = store.serviceRecord(id: row.id) {
                                editingServiceRecord = ServiceRecordSheetItem(record: record)
                            }
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            if let record = store.serviceRecord(id: row.id) {
                                editingServiceRecord = ServiceRecordSheetItem(record: record)
                            }
                        } label: {
                            Label("Edit Record", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteServiceRecord(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func odometerSection(prepared: PreparedVehicleState) -> some View {
        Section("Odometer Log") {
            if prepared.odometerRows.isEmpty {
                ContentUnavailableView(
                    "No Odometer Readings",
                    systemImage: "gauge",
                    description: Text("Tap the odometer row above or + to log a standalone odometer reading.")
                )
            } else {
                ForEach(prepared.odometerRows) { row in
                    Button {
                        if let entry = store.odometerEntry(id: row.id) {
                            editingOdometerEntry = OdometerEntrySheetItem(entry: entry)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(row.odometerText)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                                Spacer()
                                Text(row.dateText)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                            }

                            if let notes = row.notes {
                                Text(notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteOdometerEntry(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            if let entry = store.odometerEntry(id: row.id) {
                                editingOdometerEntry = OdometerEntrySheetItem(entry: entry)
                            }
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            if let entry = store.odometerEntry(id: row.id) {
                                editingOdometerEntry = OdometerEntrySheetItem(entry: entry)
                            }
                        } label: {
                            Label("Edit Reading", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteOdometerEntry(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

private struct ServiceRecordEditorSheet: View {
    private enum FocusField: Hashable {
        case description
        case category
        case notes
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicleId: Int64
    let existingRecord: ServiceRecord?

    @State private var kind: ServiceKind
    @State private var date: String
    @State private var odometerText: String
    @State private var descriptionText: String
    @State private var costText: String
    @State private var category: String
    @State private var notes: String
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isOdometerFocused: Bool = false
    @State private var isCostFocused: Bool = false
    @FocusState private var focusedField: FocusField?

    init(vehicleId: Int64, existingRecord: ServiceRecord?, initialKind: ServiceKind = .service) {
        self.vehicleId = vehicleId
        self.existingRecord = existingRecord
        _kind = State(initialValue: existingRecord?.kind ?? initialKind)
        _date = State(initialValue: existingRecord?.date ?? todayIsoDate())
        _odometerText = State(initialValue: existingRecord.map { String($0.odometer) } ?? "")
        _descriptionText = State(initialValue: existingRecord?.description ?? "")
        _costText = State(
            initialValue: existingRecord.map { Formatting.editableDollars(fromCents: $0.costCents) } ?? ""
        )
        _category = State(initialValue: existingRecord?.category ?? "")
        _notes = State(initialValue: existingRecord?.notes ?? "")
    }

    private var navigationTitleText: String {
        if existingRecord != nil {
            return kind == .repair ? "Edit Repair" : "Edit Service"
        }
        return kind == .repair ? "Add Repair" : "Add Service"
    }

    private var descriptionValidationError: String? {
        descriptionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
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

                Section("Type") {
                    Picker("Type", selection: $kind) {
                        Text("Service").tag(ServiceKind.service)
                        Text("Repair").tag(ServiceKind.repair)
                    }
                    .pickerStyle(.segmented)
                }

                Section(kind == .repair ? "Repair Record" : "Service Record") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Description")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField(
                            kind == .repair
                                ? "e.g., Alternator Replacement"
                                : "e.g., Oil Change",
                            text: $descriptionText,
                            axis: .vertical
                        )
                        .lineLimit(1...)
                        .focused($focusedField, equals: .description)
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && descriptionValidationError != nil,
                        message: descriptionValidationError
                    )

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
                }

                Section("Details (Optional)") {
                    LabeledContent("Category") {
                        TextField(
                            kind == .repair
                                ? "e.g., Drivetrain, Electrical"
                                : "e.g., Maintenance, Inspection",
                            text: $category
                        )
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .category)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Add service notes, part numbers, or shop details", text: $notes, axis: .vertical)
                            .lineLimit(2...)
                            .focused($focusedField, equals: .notes)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle(navigationTitleText)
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
        focusedField = nil
        isOdometerFocused = false
        isCostFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        if descriptionValidationError != nil || odometerValidationError != nil || costValidationError != nil {
            hasAttemptedSave = true
            if descriptionValidationError != nil {
                isOdometerFocused = false
                isCostFocused = false
                focusedField = .description
            } else if odometerValidationError != nil {
                focusedField = nil
                isCostFocused = false
                isOdometerFocused = true
            } else {
                focusedField = nil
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

        let trimmedDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptionValue = descriptionText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)

        isSaving = true
        Task { @MainActor in
            do {
                if let existingRecord {
                    try await store.updateServiceRecord(
                        id: existingRecord.id,
                        input: UpdateServiceRecord(
                            date: trimmedDate,
                            odometer: odometer,
                            description: descriptionValue,
                            costCents: costCents,
                            category: trimmedCategory.isEmpty ? nil : trimmedCategory,
                            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
                            kind: kind
                        )
                    )
                } else {
                    try await store.createServiceRecord(
                        NewServiceRecord(
                            vehicleId: vehicleId,
                            date: trimmedDate,
                            odometer: odometer,
                            description: descriptionValue,
                            costCents: costCents,
                            category: trimmedCategory.isEmpty ? nil : trimmedCategory,
                            notes: trimmedNotes.isEmpty ? nil : trimmedNotes,
                            kind: kind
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

private struct EditOdometerEntrySheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let entry: OdometerEntry

    @State private var odometerText: String
    @State private var date: String
    @State private var notes: String
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isOdometerFocused: Bool = false
    @FocusState private var isNotesFocused: Bool

    init(entry: OdometerEntry) {
        self.entry = entry
        _odometerText = State(initialValue: String(entry.odometer))
        _date = State(initialValue: entry.date)
        _notes = State(initialValue: entry.notes ?? "")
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

                Section("Odometer Reading") {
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

                    IsoDatePickerRow(title: "Date", isoDate: $date)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Add optional note", text: $notes, axis: .vertical)
                            .lineLimit(2...)
                            .focused($isNotesFocused)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle("Edit Odometer")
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
                    Button("Save") { save() }
                        .disabled(isSaving)
                }
            }
        }
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        if odometerValidationError != nil {
            hasAttemptedSave = true
            isNotesFocused = false
            isOdometerFocused = true
            OpenDiffHaptics.warning()
            return
        }

        guard let odometer = Formatting.parseOdometer(odometerText), odometer >= 0 else {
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
                try await store.updateOdometerEntry(
                    id: entry.id,
                    input: UpdateOdometerEntry(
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
