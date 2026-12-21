import OpenDiffKit
import SwiftUI

private struct ModificationSheetItem: Identifiable {
    let modification: Modification
    var id: Int64 { modification.id }
}

struct ModsView: View {
    @EnvironmentObject private var store: OpenDiffStore
    let onSwitchToGarage: () -> Void

    @State private var selectedCategory: String?
    @State private var isShowingAddMod = false
    @State private var editingMod: ModificationSheetItem?

    private func filteredModRows(from prepared: PreparedVehicleState) -> [PreparedModRow] {
        guard let selectedCategory else {
            return prepared.modRows
        }
        return prepared.modRowsByCategory[selectedCategory] ?? []
    }

    var body: some View {
        NavigationStack {
            Group {
                if store.selectedVehicle != nil,
                   let prepared = store.preparedVehicleState {
                    List {
                        buildSummarySection(prepared)

                        if !prepared.buildCategoryRows.isEmpty {
                            categoryBreakdownSection(categories: prepared.buildCategoryRows)
                        }

                        modificationsListSection(prepared: prepared)
                    }
                    .listStyle(.insetGrouped)
                } else {
                    ContentUnavailableView {
                        Label("No Vehicle Selected", systemImage: "gearshape.2")
                    } description: {
                        Text("Select or add a vehicle in Garage to track modifications and build spend.")
                    } actions: {
                        Button("Open Garage", action: onSwitchToGarage)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Mods")
            .onChange(of: store.selectedVehicleId) {
                selectedCategory = nil
            }
            .onChange(of: store.preparedVehicleState?.buildCategoryRows) { _, categories in
                if let activeCategory = selectedCategory {
                    let exists = categories?.contains { $0.category == activeCategory } ?? false
                    if !exists {
                        selectedCategory = nil
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    VehiclePickerMenu()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if store.selectedVehicle != nil {
                        Button {
                            isShowingAddMod = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add Mod")
                    }
                }
            }
            .sheet(isPresented: $isShowingAddMod) {
                if let vehicleId = store.selectedVehicleId {
                    ModificationEditorSheet(vehicleId: vehicleId, existingModification: nil)
                }
            }
            .sheet(item: $editingMod) { item in
                ModificationEditorSheet(
                    vehicleId: item.modification.vehicleId,
                    existingModification: item.modification
                )
            }
        }
    }

    @ViewBuilder
    private func buildSummarySection(_ prepared: PreparedVehicleState) -> some View {
        Section("Build Summary") {
            LabeledContent("Vehicle") {
                Text(prepared.vehicleTitle)
                    .lineLimit(1)
            }

            LabeledContent("Modifications") {
                Text(prepared.buildModCountText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.buildModCountText)
            }

            LabeledContent("Total Build Spend") {
                Text(prepared.totalBuildCostText)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.totalBuildCostText)
            }
        }
    }

    @ViewBuilder
    private func categoryBreakdownSection(categories: [PreparedBuildCategoryRow]) -> some View {
        Section {
            if selectedCategory != nil {
                Button {
                    OpenDiffHaptics.selection()
                    selectedCategory = nil
                } label: {
                    HStack {
                        Text("All Categories")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Spacer()
                        Text("Clear Filter")
                            .font(.caption)
                            .foregroundStyle(.blue)
                            .lineLimit(1)
                    }
                }
            }

            ForEach(categories) { item in
                let isSelected = selectedCategory == item.category
                Button {
                    OpenDiffHaptics.selection()
                    selectedCategory = isSelected ? nil : item.category
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(item.category)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.blue)
                                }
                            }
                            Text(item.partCountText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .openDiffNumeric()
                        }
                        Spacer()
                        Text(item.totalCostText)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .openDiffNumeric()
                    }
                    .contentShape(Rectangle())
                }
                .tint(.primary)
            }
        } header: {
            Text("Spend by Category")
        } footer: {
            Text("Tap a category to filter the build log below.")
        }
    }

    @ViewBuilder
    private func modificationsListSection(prepared: PreparedVehicleState) -> some View {
        let rows = filteredModRows(from: prepared)
        let headerTitle = selectedCategory.map { "Build Log (\($0))" } ?? "Build Log"
        Section(headerTitle) {
            if rows.isEmpty {
                ContentUnavailableView(
                    "No Modifications",
                    systemImage: "gearshape.2",
                    description: Text("Tap + to log aftermarket parts, upgrades, and build costs.")
                )
            } else {
                ForEach(rows) { row in
                    Button {
                        if let mod = store.modification(id: row.id) {
                            editingMod = ModificationSheetItem(modification: mod)
                        }
                    } label: {
                        ModificationRow(row: row)
                            .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteModification(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            if let mod = store.modification(id: row.id) {
                                editingMod = ModificationSheetItem(modification: mod)
                            }
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            if let mod = store.modification(id: row.id) {
                                editingMod = ModificationSheetItem(modification: mod)
                            }
                        } label: {
                            Label("Edit Modification", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteModification(id: row.id)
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

private struct ModificationRow: View {
    let row: PreparedModRow

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.partName)
                    .font(.headline)
                    .lineLimit(1)
                if let linkedStatus = row.linkedStatus {
                    DueStatusBadge(
                        status: linkedStatus,
                        label: row.linkedStatusLabel,
                        systemImage: row.linkedStatusSystemImage
                    )
                }
                Spacer()
                Text(row.costText)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .openDiffNumeric()
            }

            HStack(spacing: 8) {
                if let brand = row.brand {
                    Text(brand)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                StatusPill(text: row.category, color: .secondary)

                Text(row.installDateText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .layoutPriority(2)

                if let installOdometerText = row.installOdometerText {
                    Text(installOdometerText)
                        .lineLimit(1)
                        .openDiffNumeric()
                        .layoutPriority(1)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let linkedRuleName = row.linkedRuleName {
                Label(
                    "Reminder: \(linkedRuleName)",
                    systemImage: "wrench.and.screwdriver"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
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

private struct ModificationEditorSheet: View {
    private enum FocusField: Hashable {
        case partName
        case brand
        case category
        case linkedServiceType
        case notes
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    private static let suggestedCategories = [
        "Engine",
        "Suspension",
        "Brakes",
        "Wheels & Tires",
        "Exhaust",
        "Exterior",
        "Interior",
        "Electrical",
        "Other",
    ]

    let vehicleId: Int64
    let existingModification: Modification?

    @State private var partName: String
    @State private var brand: String
    @State private var category: String
    @State private var installDate: String
    @State private var installOdometerText: String
    @State private var costText: String
    @State private var notes: String
    @State private var trackMaintenanceInterval = false
    @State private var linkedServiceType = ""
    @State private var intervalMilesText = ""
    @State private var intervalMonthsText = ""
    @State private var isSaving = false
    @State private var hasAttemptedSave = false
    @State private var inlineError: String?
    @State private var isInstallOdometerFocused = false
    @State private var isCostFocused = false
    @State private var isIntervalMilesFocused = false
    @State private var isIntervalMonthsFocused = false
    @FocusState private var focusedField: FocusField?

    init(vehicleId: Int64, existingModification: Modification?) {
        self.vehicleId = vehicleId
        self.existingModification = existingModification
        _partName = State(initialValue: existingModification?.partName ?? "")
        _brand = State(initialValue: existingModification?.brand ?? "")
        _category = State(initialValue: existingModification?.category ?? "")
        _installDate = State(initialValue: existingModification?.installDate ?? todayIsoDate())
        _installOdometerText = State(
            initialValue: existingModification?.installOdometer.map(String.init) ?? ""
        )
        _costText = State(
            initialValue: existingModification.map { Formatting.editableDollars(fromCents: $0.costCents) } ?? ""
        )
        _notes = State(initialValue: existingModification?.notes ?? "")
    }

    private var partNameValidationError: String? {
        partName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
    }

    private var categoryValidationError: String? {
        category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
    }

    private var installOdometerValidationError: String? {
        let trimmed = installOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = Formatting.parseOdometer(trimmed), parsed >= 0 else {
            return "Enter a valid whole number"
        }
        return nil
    }

    private var costValidationError: String? {
        let trimmed = costText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = Formatting.parseCurrencyToCents(trimmed), parsed >= 0 else {
            return "Enter a valid amount (e.g., 450.00)"
        }
        return nil
    }

    private var isMissingBothIntervals: Bool {
        guard existingModification == nil && trackMaintenanceInterval else { return false }
        return intervalMilesText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && intervalMonthsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var intervalMilesFormatError: String? {
        guard existingModification == nil && trackMaintenanceInterval else { return nil }
        let trimmedMiles = intervalMilesText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMiles.isEmpty else { return nil }
        guard let parsed = Formatting.parseOdometer(trimmedMiles), parsed > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var intervalMonthsFormatError: String? {
        guard existingModification == nil && trackMaintenanceInterval else { return nil }
        let trimmedMonths = intervalMonthsText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMonths.isEmpty else { return nil }
        guard let parsed = Int32(trimmedMonths), parsed > 0 else {
            return "Enter a positive whole number"
        }
        return nil
    }

    private var intervalMilesValidationError: String? {
        intervalMilesFormatError ?? (isMissingBothIntervals ? "Enter miles or months interval" : nil)
    }

    private var intervalMonthsValidationError: String? {
        intervalMonthsFormatError ?? (isMissingBothIntervals ? "Enter miles or months interval" : nil)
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

                Section("Part Details") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Part Name")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("e.g., Bilstein B8 Struts", text: $partName, axis: .vertical)
                            .lineLimit(1...)
                            .focused($focusedField, equals: .partName)
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && partNameValidationError != nil,
                        message: partNameValidationError
                    )

                    LabeledContent("Brand (Optional)") {
                        TextField("Optional", text: $brand)
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .brand)
                    }

                    LabeledContent("Category") {
                        TextField("e.g., Suspension", text: $category)
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .category)
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && categoryValidationError != nil,
                        message: categoryValidationError
                    )

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Self.suggestedCategories, id: \.self) { suggestion in
                                let isMatch = category.trimmingCharacters(in: .whitespacesAndNewlines)
                                    .caseInsensitiveCompare(suggestion) == .orderedSame
                                Button {
                                    OpenDiffHaptics.selection()
                                    category = suggestion
                                } label: {
                                    StatusPill(
                                        text: suggestion,
                                        color: isMatch ? .accentColor : .secondary
                                    )
                                    .frame(minHeight: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("Installation & Cost") {
                    IsoDatePickerRow(title: "Install Date", isoDate: $installDate)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Install Odometer (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        NumericTextField(
                            placeholder: "Optional",
                            text: $installOdometerText,
                            keyboardType: .numberPad,
                            isFocused: $isInstallOdometerFocused
                        )
                        .openDiffNumeric()
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && installOdometerValidationError != nil,
                        message: installOdometerValidationError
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

                if existingModification == nil {
                    Section {
                        Toggle("Track Maintenance Interval", isOn: $trackMaintenanceInterval)

                        if trackMaintenanceInterval {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Service Name (Optional)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                TextField("Defaults to Part Name", text: $linkedServiceType, axis: .vertical)
                                    .lineLimit(1...)
                                    .focused($focusedField, equals: .linkedServiceType)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Interval Miles (mi)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                NumericTextField(
                                    placeholder: "e.g., 5,000",
                                    text: $intervalMilesText,
                                    keyboardType: .numberPad,
                                    isFocused: $isIntervalMilesFocused
                                )
                                .openDiffNumeric()
                            }
                            .openDiffValidationHighlight(
                                isInvalid: hasAttemptedSave && (isMissingBothIntervals || intervalMilesFormatError != nil),
                                message: intervalMilesFormatError
                            )

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Interval Months")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                NumericTextField(
                                    placeholder: "e.g., 12",
                                    text: $intervalMonthsText,
                                    keyboardType: .numberPad,
                                    isFocused: $isIntervalMonthsFocused
                                )
                                .openDiffNumeric()
                            }
                            .openDiffValidationHighlight(
                                isInvalid: hasAttemptedSave && (isMissingBothIntervals || intervalMonthsFormatError != nil),
                                message: intervalMonthsFormatError
                            )

                            if hasAttemptedSave && isMissingBothIntervals {
                                OpenDiffValidationMessageView(message: "Enter miles or months interval")
                            }
                        }
                    } header: {
                        Text("Maintenance Interval (Optional)")
                    } footer: {
                        if trackMaintenanceInterval {
                            Text("Creates a recurring maintenance rule seeded with this install date and odometer.")
                        }
                    }
                }

                Section("Notes (Optional)") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Notes, torque specs, or part numbers", text: $notes, axis: .vertical)
                            .lineLimit(2...)
                            .focused($focusedField, equals: .notes)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle(existingModification == nil ? "Add Modification" : "Edit Modification")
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
        isInstallOdometerFocused = false
        isCostFocused = false
        isIntervalMilesFocused = false
        isIntervalMonthsFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        let hasValidationFailure = partNameValidationError != nil
            || categoryValidationError != nil
            || installOdometerValidationError != nil
            || costValidationError != nil
            || intervalMilesValidationError != nil
            || intervalMonthsValidationError != nil

        if hasValidationFailure {
            hasAttemptedSave = true
            isInstallOdometerFocused = false
            isCostFocused = false
            isIntervalMilesFocused = false
            isIntervalMonthsFocused = false
            if partNameValidationError != nil {
                focusedField = .partName
            } else if categoryValidationError != nil {
                focusedField = .category
            } else if installOdometerValidationError != nil {
                focusedField = nil
                isInstallOdometerFocused = true
            } else if costValidationError != nil {
                focusedField = nil
                isCostFocused = true
            } else if intervalMilesValidationError != nil {
                focusedField = nil
                isIntervalMilesFocused = true
            } else {
                focusedField = nil
                isIntervalMonthsFocused = true
            }
            OpenDiffHaptics.warning()
            return
        }

        guard let costCents = Formatting.parseCurrencyToCents(costText), costCents >= 0 else {
            hasAttemptedSave = true
            OpenDiffHaptics.warning()
            return
        }

        let trimmedOdometer = installOdometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let installOdometer: Int64? = trimmedOdometer.isEmpty ? nil : Formatting.parseOdometer(trimmedOdometer)

        var linkedRule: NewLinkedMaintenanceRule?
        if existingModification == nil && trackMaintenanceInterval {
            let trimmedMiles = intervalMilesText.trimmingCharacters(in: .whitespacesAndNewlines)
            let intervalMiles: Int64? = trimmedMiles.isEmpty ? nil : Formatting.parseOdometer(trimmedMiles)

            let trimmedMonths = intervalMonthsText.trimmingCharacters(in: .whitespacesAndNewlines)
            let intervalMonths: Int32? = trimmedMonths.isEmpty ? nil : Int32(trimmedMonths)

            let trimmedServiceType = linkedServiceType.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedRuleNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedCountdownDisplay: CountdownDisplay
            switch (intervalMiles != nil, intervalMonths != nil) {
            case (true, true):
                resolvedCountdownDisplay = .both
            case (true, false):
                resolvedCountdownDisplay = .miles
            case (false, true):
                resolvedCountdownDisplay = .days
            case (false, false):
                resolvedCountdownDisplay = .both
            }
            linkedRule = NewLinkedMaintenanceRule(
                serviceType: trimmedServiceType.isEmpty ? nil : trimmedServiceType,
                intervalMiles: intervalMiles,
                intervalMonths: intervalMonths,
                notes: trimmedRuleNotes.isEmpty ? nil : trimmedRuleNotes,
                countdownDisplay: resolvedCountdownDisplay
            )
        }

        clearFocus()

        let trimmedBrand = brand.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBrand = trimmedBrand.isEmpty ? nil : trimmedBrand
        let normalizedNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
        let normalizedPartName = partName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedDate = installDate.trimmingCharacters(in: .whitespacesAndNewlines)

        isSaving = true
        Task { @MainActor in
            do {
                if let existing = existingModification {
                    try await store.updateModification(
                        id: existing.id,
                        input: UpdateModification(
                            partName: normalizedPartName,
                            brand: normalizedBrand,
                            category: normalizedCategory,
                            installDate: normalizedDate,
                            installOdometer: installOdometer,
                            costCents: costCents,
                            notes: normalizedNotes,
                            maintenanceRuleId: existing.maintenanceRuleId
                        )
                    )
                } else {
                    let newMod = NewModification(
                        vehicleId: vehicleId,
                        partName: normalizedPartName,
                        brand: normalizedBrand,
                        category: normalizedCategory,
                        installDate: normalizedDate,
                        installOdometer: installOdometer,
                        costCents: costCents,
                        notes: normalizedNotes,
                        maintenanceRuleId: nil
                    )
                    if let linkedRule {
                        try await store.createModificationWithRule(newMod, linkedRule: linkedRule)
                    } else {
                        try await store.createModification(newMod)
                    }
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
