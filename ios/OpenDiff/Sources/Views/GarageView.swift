import OpenDiffKit
import SwiftUI
import UniformTypeIdentifiers

private struct VehicleSheetItem: Identifiable {
    let vehicle: Vehicle
    var id: Int64 { vehicle.id }
}

struct GarageView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @State private var isShowingAddVehicle = false
    @State private var editingVehicle: VehicleSheetItem?
    @State private var isShowingCsvImporter = false
    @State private var isShowingJsonImporter = false
    @State private var isShowingExportSheet = false
    @State private var isImportingJson = false
    @State private var jsonImportError: String?

    var body: some View {
        NavigationStack {
            List {
                vehiclesSection
                importSection
                exportSection
                settingsSection
                databaseStatusSection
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
            .sheet(isPresented: $isShowingCsvImporter) {
                if let vehicle = store.selectedVehicle {
                    CsvImportSheet(vehicle: vehicle)
                }
            }
            .sheet(isPresented: $isShowingExportSheet) {
                if let vehicle = store.selectedVehicle {
                    VehicleExportSheet(vehicle: vehicle)
                }
            }
            .fileImporter(
                isPresented: $isShowingJsonImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleJsonBackupImport(result)
            }
        }
    }

    private func vehicleSubtitle(for vehicle: Vehicle, isSelected: Bool) -> String {
        var parts: [String] = []
        if isSelected, let currentOdometer = store.currentOdometer {
            parts.append(Formatting.odometer(currentOdometer))
        }
        if let plate = vehicle.licensePlate, !plate.isEmpty {
            parts.append(plate)
        }
        if parts.isEmpty {
            if vehicle.year == nil {
                return "Equipment"
            }
            return isSelected ? "Active" : "Tap to select"
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var vehiclesSection: some View {
        Section("Vehicles & Equipment") {
            if store.vehicles.isEmpty {
                ContentUnavailableView(
                    "No Vehicles Yet",
                    systemImage: "car",
                    description: Text("Add a car, truck, or equipment like a mower to start tracking.")
                )
            } else {
                ForEach(store.vehicles, id: \.id) { vehicle in
                    let isSelected = vehicle.id == store.selectedVehicleId
                    HStack(spacing: 12) {
                        HStack(spacing: 12) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.45))
                                .frame(width: 22)

                            VehicleAvatarView(icon: vehicle.icon, colorHex: vehicle.colorHex, size: 42)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(Formatting.vehicleTitle(vehicle))
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)

                                Text(vehicleSubtitle(for: vehicle, isSelected: isSelected))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            OpenDiffHaptics.selection()
                            Task {
                                await store.selectVehicle(vehicle.id)
                            }
                        }
                        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
                        .accessibilityLabel(
                            isSelected
                                ? "\(Formatting.vehicleTitle(vehicle)), Active Vehicle"
                                : "Select \(Formatting.vehicleTitle(vehicle))"
                        )

                        Button {
                            editingVehicle = VehicleSheetItem(vehicle: vehicle)
                        } label: {
                            Image(systemName: "pencil")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Edit \(Formatting.vehicleTitle(vehicle))")
                    }
                    .padding(.vertical, 2)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteVehicle(id: vehicle.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            editingVehicle = VehicleSheetItem(vehicle: vehicle)
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        if !isSelected {
                            Button {
                                OpenDiffHaptics.selection()
                                Task {
                                    await store.selectVehicle(vehicle.id)
                                }
                            } label: {
                                Label("Select Vehicle", systemImage: "checkmark.circle")
                            }
                        }

                        Button {
                            editingVehicle = VehicleSheetItem(vehicle: vehicle)
                        } label: {
                            Label("Edit Vehicle", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteVehicle(id: vehicle.id)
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
    private var importSection: some View {
        Section("Import & Restore") {
            if let vehicle = store.selectedVehicle {
                Button {
                    isShowingCsvImporter = true
                } label: {
                    Label(
                        "Import CSV for \(Formatting.vehicleTitle(vehicle))",
                        systemImage: "square.and.arrow.down"
                    )
                    .lineLimit(1)
                }
            } else {
                Text("Select or add a vehicle to import LubeLogger CSV exports.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                jsonImportError = nil
                isShowingJsonImporter = true
            } label: {
                Label("Restore OpenDiff Vehicle JSON Backup", systemImage: "arrow.clockwise.icloud")
            }
            .disabled(isImportingJson)

            if let summary = store.lastImportSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Last CSV Import: \(Formatting.importKindTitle(summary.kind))")
                        .font(.subheadline.weight(.medium))
                    Text("Imported \(summary.importedCount), skipped \(summary.skippedDuplicates) duplicate(s).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .openDiffNumeric()
                }
            }

            if let jsonSummary = store.lastJsonImportSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text(jsonSummary.createdVehicle ? "Restored New Vehicle (#\(jsonSummary.vehicleId))" : "Merged JSON into Vehicle #\(jsonSummary.vehicleId)")
                        .font(.subheadline.weight(.medium))
                    Text(
                        "Added \(jsonSummary.importedServiceRecords) service, \(jsonSummary.importedFuelEntries) fuel, \(jsonSummary.importedOdometerEntries) odometer, \(jsonSummary.importedMaintenanceRules) rules, \(jsonSummary.importedModifications) mods (\(jsonSummary.skippedDuplicates) skipped)."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .openDiffNumeric()
                }
            }

            if let jsonImportError {
                Text(jsonImportError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var exportSection: some View {
        Section("Build & Service Sheet Export") {
            if let vehicle = store.selectedVehicle {
                Button {
                    isShowingExportSheet = true
                } label: {
                    Label(
                        "Export Data or Build Sheet",
                        systemImage: "square.and.arrow.up"
                    )
                }

                Text("Export PDF, Markdown, JSON backup, Unified CSV, or LubeLogger CSV bundle for \(Formatting.vehicleTitle(vehicle)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Select or add a vehicle to export its build and service history.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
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

    @ViewBuilder
    private var databaseStatusSection: some View {
        Section("Storage & Engine") {
            LabeledContent("Storage", value: store.storageLocation?.rawValue ?? "Initializing...")
            if let pragmas = store.pragmaStatus {
                LabeledContent("Journal Mode", value: pragmas.journalMode.uppercased())
                LabeledContent("Synchronous", value: pragmas.synchronous == 2 ? "FULL (2)" : "\(pragmas.synchronous)")
                LabeledContent("Foreign Keys", value: pragmas.foreignKeys ? "ON" : "OFF")
                LabeledContent("Schema Version") {
                    Text("v\(pragmas.userVersion)")
                        .openDiffNumeric()
                }
            }
            if let path = store.databaseURL?.path {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private func handleJsonBackupImport(_ result: Result<[URL], Error>) {
        jsonImportError = nil
        switch result {
        case let .success(urls):
            guard !isImportingJson, let url = urls.first else { return }
            isImportingJson = true
            Task { @MainActor in
                defer { isImportingJson = false }
                do {
                    _ = try await store.importVehicleJson(fileURL: url)
                    OpenDiffHaptics.success()
                } catch {
                    jsonImportError = store.describeError(error)
                    OpenDiffHaptics.error()
                }
            }
        case let .failure(error):
            jsonImportError = store.describeError(error)
            OpenDiffHaptics.error()
        }
    }
}

private enum VehicleExportFormat: String, CaseIterable, Identifiable {
    case pdf = "PDF (.pdf)"
    case markdown = "Markdown (.md)"
    case json = "JSON Backup (.json)"
    case unifiedCsv = "Unified CSV (.csv)"
    case lubeLogger = "LubeLogger CSVs (5 files)"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .pdf:
            return "PDF Sheet"
        case .markdown:
            return "Markdown Sheet"
        case .json:
            return "JSON Backup"
        case .unifiedCsv:
            return "Unified CSV"
        case .lubeLogger:
            return "LubeLogger CSV Bundle"
        }
    }

    var iconName: String {
        switch self {
        case .pdf:
            return "doc.fill"
        case .markdown:
            return "doc.richtext"
        case .json:
            return "curlybraces"
        case .unifiedCsv, .lubeLogger:
            return "tablecells"
        }
    }
}

private struct VehicleExportSheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicle: Vehicle

    @State private var selectedFormat: VehicleExportFormat = .pdf
    @State private var exportedContent: String = ""
    @State private var exportedByteCount: Int = 0
    @State private var exportedFileURLs: [URL] = []
    @State private var isExporting: Bool = false
    @State private var inlineError: String?

    private var fileSlug: String {
        let base = Formatting.vehicleTitle(vehicle)
            .lowercased()
            .map { ch -> Character in
                if ch.isLetter || ch.isNumber {
                    return ch
                }
                return "-"
            }
        let collapsed = String(base)
            .split(separator: "-")
            .joined(separator: "-")
        return collapsed.isEmpty ? "vehicle-\(vehicle.id)" : collapsed
    }

    private func filename(for format: VehicleExportFormat) -> String {
        switch format {
        case .pdf:
            return "\(fileSlug)-build-service-sheet.pdf"
        case .markdown:
            return "\(fileSlug)-build-service-sheet.md"
        case .json:
            return "\(fileSlug)-backup.json"
        case .unifiedCsv:
            return "\(fileSlug)-unified-log.csv"
        case .lubeLogger:
            return "\(fileSlug)-lubelogger-csvs"
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Vehicle") {
                    Text(Formatting.vehicleTitle(vehicle))
                        .font(.headline)
                }

                Section("Export Format") {
                    Picker("Format", selection: $selectedFormat) {
                        ForEach(VehicleExportFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .pickerStyle(.menu)
                }

                if isExporting {
                    Section("Generating Export") {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Preparing \(selectedFormat.shortLabel)…")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let inlineError {
                    Section("Export Error") {
                        Text(inlineError)
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                } else if !exportedFileURLs.isEmpty {
                    let singleFilename = filename(for: selectedFormat)
                    Section("Share or Save Files") {
                        if exportedFileURLs.count == 1, let singleURL = exportedFileURLs.first {
                            ShareLink(
                                item: singleURL,
                                preview: SharePreview(
                                    singleFilename,
                                    image: Image(systemName: selectedFormat.iconName)
                                )
                            ) {
                                Label(
                                    "Share \(selectedFormat.shortLabel)",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            LabeledContent("Filename", value: singleFilename)
                        } else {
                            ShareLink(items: exportedFileURLs) {
                                Label(
                                    "Share \(selectedFormat.shortLabel)",
                                    systemImage: "square.and.arrow.up"
                                )
                            }
                            LabeledContent(
                                "Files",
                                value: exportedFileURLs.map(\.lastPathComponent).joined(separator: ", ")
                            )
                        }
                    }

                    Section("Preview") {
                        if selectedFormat == .pdf {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Ready to Share PDF Build & Service Sheet", systemImage: "doc.fill")
                                    .font(.subheadline.weight(.semibold))
                                LabeledContent("Latest Odometer") {
                                    Text(store.currentOdometer.map(Formatting.odometer) ?? "Not recorded")
                                        .openDiffNumeric()
                                }
                                LabeledContent("Records Included") {
                                    Text("\(store.serviceRecords.count) service, \(store.modifications.count) mods, \(store.maintenanceEvaluations.count) rules")
                                        .openDiffNumeric()
                                }
                                LabeledContent("Total Build Spend") {
                                    Text(Formatting.cents(store.buildCostSummary?.totalCostCents ?? 0))
                                        .openDiffNumeric()
                                }
                                LabeledContent("Document Size") {
                                    Text("\(exportedByteCount) bytes")
                                        .openDiffNumeric()
                                }
                            }
                            .font(.caption)
                        } else {
                            DisclosureGroup("Inspect Generated \(selectedFormat.shortLabel)") {
                                Text(exportedContent)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Export Data")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: selectedFormat) {
                await regenerateExport()
            }
        }
    }

    private func regenerateExport() async {
        let format = selectedFormat
        let targetFilename = filename(for: format)
        inlineError = nil
        exportedContent = ""
        exportedByteCount = 0
        exportedFileURLs = []
        isExporting = true
        defer { isExporting = false }

        do {
            let tempRoot = FileManager.default.temporaryDirectory
            switch format {
            case .pdf:
                let data = try await store.exportVehiclePdf(vehicleId: vehicle.id)
                guard !Task.isCancelled else { return }
                let fileURL = tempRoot.appendingPathComponent(targetFilename)
                try data.write(to: fileURL, options: .atomic)
                exportedContent = ""
                exportedByteCount = data.count
                exportedFileURLs = [fileURL]
            case .markdown:
                let content = try await store.exportVehicleMarkdown(vehicleId: vehicle.id)
                guard !Task.isCancelled else { return }
                let fileURL = tempRoot.appendingPathComponent(targetFilename)
                let data = Data(content.utf8)
                try data.write(to: fileURL, options: .atomic)
                exportedContent = content
                exportedByteCount = data.count
                exportedFileURLs = [fileURL]
            case .json:
                let content = try await store.exportVehicleJson(vehicleId: vehicle.id)
                guard !Task.isCancelled else { return }
                let fileURL = tempRoot.appendingPathComponent(targetFilename)
                let data = Data(content.utf8)
                try data.write(to: fileURL, options: .atomic)
                exportedContent = content
                exportedByteCount = data.count
                exportedFileURLs = [fileURL]
            case .unifiedCsv:
                let content = try await store.exportVehicleUnifiedCsv(vehicleId: vehicle.id)
                guard !Task.isCancelled else { return }
                let fileURL = tempRoot.appendingPathComponent(targetFilename)
                let data = Data(content.utf8)
                try data.write(to: fileURL, options: .atomic)
                exportedContent = content
                exportedByteCount = data.count
                exportedFileURLs = [fileURL]
            case .lubeLogger:
                let bundle = try await store.exportLubeLoggerCsvs(vehicleId: vehicle.id)
                guard !Task.isCancelled else { return }
                let bundleDir = tempRoot.appendingPathComponent(targetFilename, isDirectory: true)
                try FileManager.default.createDirectory(
                    at: bundleDir,
                    withIntermediateDirectories: true
                )
                let namedFiles: [(String, String)] = [
                    ("fuel.csv", bundle.fuelCsv),
                    ("service.csv", bundle.serviceCsv),
                    ("repairs.csv", bundle.repairsCsv),
                    ("upgrades.csv", bundle.upgradesCsv),
                    ("odometer.csv", bundle.odometerCsv)
                ]
                var urls: [URL] = []
                var previewSections: [String] = []
                var totalBytes = 0
                for (name, csv) in namedFiles {
                    let url = bundleDir.appendingPathComponent(name)
                    let data = Data(csv.utf8)
                    try data.write(to: url, options: .atomic)
                    urls.append(url)
                    totalBytes += data.count
                    previewSections.append("=== \(name) ===\n\(csv)")
                }
                exportedContent = previewSections.joined(separator: "\n")
                exportedByteCount = totalBytes
                exportedFileURLs = urls
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            exportedContent = ""
            exportedByteCount = 0
            exportedFileURLs = []
            inlineError = store.describeError(error)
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
                    NumericTextField(
                        placeholder: "Year (Optional for Equipment)",
                        text: $yearText,
                        keyboardType: .numberPad,
                        isFocused: $isYearFocused
                    )
                    .openDiffNumeric()
                    .openDiffValidationHighlight(
                        isInvalid: hasAttemptedSave && yearValidationError != nil,
                        message: yearValidationError
                    )

                    TextField("Make (e.g., Subaru, Honda)", text: $make)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .make)
                        .openDiffValidationHighlight(
                            isInvalid: hasAttemptedSave && makeValidationError != nil,
                            message: makeValidationError
                        )

                    TextField("Model (e.g., Outback, HRX217)", text: $model)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .focused($focusedField, equals: .model)
                        .openDiffValidationHighlight(
                            isInvalid: hasAttemptedSave && modelValidationError != nil,
                            message: modelValidationError
                        )
                }

                Section("Details (Optional)") {
                    TextField("VIN / Serial Number", text: $vin)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .vin)

                    TextField("License Plate", text: $licensePlate)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .licensePlate)

                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                        .focused($focusedField, equals: .notes)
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
