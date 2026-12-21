import OpenDiffKit
import SwiftUI

private struct VehicleSheetItem: Identifiable {
    let vehicle: Vehicle
    var id: Int64 { vehicle.id }
}

struct GarageView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @State private var isShowingAddVehicle = false
    @State private var editingVehicle: VehicleSheetItem?

    var body: some View {
        NavigationStack {
            List {
                vehiclesSection
                analyticsSection
                dataManagementSection
                settingsSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Garage")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isShowingAddVehicle = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add Vehicle")
                }
            }
            .sheet(isPresented: $isShowingAddVehicle) {
                NavigationStack {
                    AddVehicleSetupForm(
                        onCancel: {
                            isShowingAddVehicle = false
                        },
                        onCompleted: { _, _ in
                            isShowingAddVehicle = false
                        }
                    )
                }
            }
            .sheet(item: $editingVehicle) { item in
                VehicleEditorSheet(vehicle: item.vehicle)
            }
        }
    }

    @ViewBuilder
    private var vehiclesSection: some View {
        Section("Vehicles & Equipment") {
            if store.preparedGarageVehicles.isEmpty {
                ContentUnavailableView(
                    "No Vehicles Yet",
                    systemImage: "car",
                    description: Text("Add a car, truck, or equipment like a mower to start tracking.")
                )
            } else {
                ForEach(store.preparedGarageVehicles) { row in
                    HStack(spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: row.isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(row.isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                                .frame(width: 22)

                            VehicleAvatarView(icon: row.icon, colorHex: row.colorHex, size: 42)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                if let subtitleText = row.subtitleText {
                                    Text(subtitleText)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .openDiffNumeric()
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            OpenDiffHaptics.selection()
                            Task {
                                await store.selectVehicle(row.id)
                            }
                        }
                        .accessibilityAddTraits(row.isSelected ? [.isButton, .isSelected] : [.isButton])
                        .accessibilityLabel(row.accessibilitySelectLabel)

                        Button {
                            if let vehicle = store.vehicle(id: row.id) {
                                editingVehicle = VehicleSheetItem(vehicle: vehicle)
                            }
                        } label: {
                            Image(systemName: "pencil")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 32, height: 32)
                                .background(Color(.tertiarySystemFill), in: Circle())
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(row.accessibilityEditLabel)
                    }
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteVehicle(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            if let vehicle = store.vehicle(id: row.id) {
                                editingVehicle = VehicleSheetItem(vehicle: vehicle)
                            }
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        if !row.isSelected {
                            Button {
                                OpenDiffHaptics.selection()
                                Task {
                                    await store.selectVehicle(row.id)
                                }
                            } label: {
                                Label("Select Vehicle", systemImage: "checkmark.circle")
                            }
                        }

                        Button {
                            if let vehicle = store.vehicle(id: row.id) {
                                editingVehicle = VehicleSheetItem(vehicle: vehicle)
                            }
                        } label: {
                            Label("Edit Vehicle", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteVehicle(id: row.id)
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
    private var analyticsSection: some View {
        Section("Vehicle Analytics") {
            if let prepared = store.preparedVehicleState {
                let analytics = prepared.vehicleAnalytics
                NavigationLink {
                    VehicleAnalyticsView()
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Total Cost of Ownership")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(analytics.totalSpendText)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .openDiffNumeric()
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("Per Distance")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(analytics.costPerDistanceText)
                                    .font(.headline)
                                    .foregroundStyle(analytics.costPerDistanceText == "—" ? .secondary : .primary)
                                    .openDiffNumeric()
                            }
                        }

                        Text(analytics.categorySplitSummaryText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .openDiffNumeric()
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("Select or add a vehicle to view ownership cost, modification spend, and monthly activity.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var dataManagementSection: some View {
        Section("Data Management") {
            NavigationLink {
                DataManagementView()
            } label: {
                Label("Import, Backup & Export", systemImage: "externaldrive.badge.icloud")
            }
        }
    }

    @ViewBuilder
    private var settingsSection: some View {
        Section("Settings") {
            NavigationLink {
                SettingsView()
            } label: {
                Label("Scanner & App Settings", systemImage: "gearshape")
            }
        }
    }
}

private struct VehicleEditorSheet: View {
    private enum FocusField: Hashable {
        case emoji
        case make
        case model
        case vin
        case licensePlate
        case notes
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicle: Vehicle

    @State private var icon: String
    @State private var colorHex: String
    @State private var yearText: String
    @State private var make: String
    @State private var model: String
    @State private var vin: String
    @State private var licensePlate: String
    @State private var notes: String
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isYearFocused: Bool = false
    @FocusState private var focusedField: FocusField?

    init(vehicle: Vehicle) {
        self.vehicle = vehicle
        _icon = State(initialValue: vehicle.icon)
        _colorHex = State(initialValue: vehicle.colorHex)
        _yearText = State(initialValue: vehicle.year.map(String.init) ?? "")
        _make = State(initialValue: vehicle.make)
        _model = State(initialValue: vehicle.model)
        _vin = State(initialValue: vehicle.vin ?? "")
        _licensePlate = State(initialValue: vehicle.licensePlate ?? "")
        _notes = State(initialValue: vehicle.notes ?? "")
    }

    private var yearValidationError: String? {
        let trimmed = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard Int32(trimmed) != nil else {
            return "Enter a valid whole year"
        }
        return nil
    }

    private var makeValidationError: String? {
        make.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
    }

    private var modelValidationError: String? {
        model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Required" : nil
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

                Section("Badge & Color") {
                    VehicleAppearancePicker(
                        icon: $icon,
                        colorHex: $colorHex,
                        focusedField: $focusedField,
                        emojiFocusValue: .emoji
                    )
                }

                Section("Vehicle or Equipment") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Year (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        NumericTextField(
                            placeholder: "e.g., 2006",
                            text: $yearText,
                            keyboardType: .numberPad,
                            isFocused: $isYearFocused
                        )
                        .openDiffNumeric()
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && yearValidationError != nil,
                        message: yearValidationError
                    )

                    LabeledContent("Make") {
                        TextField("e.g., Nissan", text: $make)
                            .textInputAutocapitalization(.words)
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .make)
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && makeValidationError != nil,
                        message: makeValidationError
                    )

                    LabeledContent("Model") {
                        TextField("e.g., Altima", text: $model)
                            .textInputAutocapitalization(.words)
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .model)
                    }
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && modelValidationError != nil,
                        message: modelValidationError
                    )
                }

                Section("Details (Optional)") {
                    LabeledContent("VIN / Serial") {
                        TextField("Optional", text: $vin)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .vin)
                    }

                    LabeledContent("License Plate") {
                        TextField("Optional", text: $licensePlate)
                            .textInputAutocapitalization(.characters)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .submitLabel(.done)
                            .focused($focusedField, equals: .licensePlate)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes (Optional)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Add optional vehicle or trim notes", text: $notes, axis: .vertical)
                            .lineLimit(2...5)
                            .focused($focusedField, equals: .notes)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle("Edit Vehicle")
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
        isYearFocused = false
        dismissKeyboard()
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        if yearValidationError != nil || makeValidationError != nil || modelValidationError != nil {
            hasAttemptedSave = true
            isYearFocused = false
            if yearValidationError != nil {
                focusedField = nil
                isYearFocused = true
            } else if makeValidationError != nil {
                focusedField = .make
            } else {
                focusedField = .model
            }
            OpenDiffHaptics.warning()
            return
        }

        clearFocus()

        let trimmedYear = yearText.trimmingCharacters(in: .whitespacesAndNewlines)
        let parsedYear: Int32? = trimmedYear.isEmpty ? nil : Int32(trimmedYear)
        let makeValue = make.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelValue = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let plateValue = licensePlate.trimmingCharacters(in: .whitespacesAndNewlines)
        let vinValue = vin.trimmingCharacters(in: .whitespacesAndNewlines)
        let notesValue = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIcon = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedIcon = trimmedIcon.isEmpty ? OpenDiffClient.defaultVehicleIcon : trimmedIcon
        let resolvedColorHex = VehicleColorPalette.normalizeHex(colorHex)

        isSaving = true
        Task { @MainActor in
            do {
                try await store.updateVehicle(
                    id: vehicle.id,
                    input: UpdateVehicle(
                        year: parsedYear,
                        make: makeValue,
                        model: modelValue,
                        licensePlate: plateValue.isEmpty ? nil : plateValue,
                        vin: vinValue.isEmpty ? nil : vinValue,
                        notes: notesValue.isEmpty ? nil : notesValue,
                        icon: resolvedIcon,
                        colorHex: resolvedColorHex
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
