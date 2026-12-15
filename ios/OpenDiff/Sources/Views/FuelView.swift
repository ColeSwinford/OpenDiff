import OpenDiffKit
import SwiftUI

private struct FuelEntrySheetItem: Identifiable {
    let entry: FuelEntry
    var id: Int64 { entry.id }
}

struct FuelView: View {
    @EnvironmentObject private var store: OpenDiffStore
    let onSwitchToGarage: () -> Void

    @State private var isShowingAddFuel = false
    @State private var editingFuelEntry: FuelEntrySheetItem?

    var body: some View {
        NavigationStack {
            Group {
                if store.selectedVehicle != nil,
                   let prepared = store.preparedVehicleState {
                    List {
                        economySummarySection(prepared)
                        segmentsSection(prepared.fuelSegmentRows)
                        entriesSection(prepared.fuelRows)
                    }
                    .listStyle(.insetGrouped)
                } else {
                    ContentUnavailableView {
                        Label("No Vehicle Selected", systemImage: "fuelpump")
                    } description: {
                        Text("Select or add a vehicle in Garage to track fuel economy.")
                    } actions: {
                        Button("Open Garage", action: onSwitchToGarage)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Fuel & Economy")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    VehiclePickerMenu()
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if store.selectedVehicle != nil {
                        NavigationLink {
                            FuelAnalyticsView()
                        } label: {
                            Image(systemName: "chart.xyaxis.line")
                        }
                        .accessibilityLabel("Fuel Analytics")

                        Button {
                            isShowingAddFuel = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Add Fuel Entry")
                    }
                }
            }
            .sheet(isPresented: $isShowingAddFuel) {
                if let vehicleId = store.selectedVehicleId {
                    AddFuelEntrySheet(vehicleId: vehicleId, existingEntry: nil)
                }
            }
            .sheet(item: $editingFuelEntry) { item in
                AddFuelEntrySheet(
                    vehicleId: item.entry.vehicleId,
                    existingEntry: item.entry
                )
            }
        }
    }

    @ViewBuilder
    private func economySummarySection(_ prepared: PreparedVehicleState) -> some View {
        Section("Overall Economy") {
            LabeledContent("Average Economy") {
                Text(prepared.overallEconomyText)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.overallEconomyText)
            }

            LabeledContent("Total Fuel") {
                Text(prepared.totalFuelText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.totalFuelText)
            }

            LabeledContent("Tracked Distance") {
                Text(prepared.trackedDistanceText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.trackedDistanceText)
            }

            LabeledContent("Total Spend") {
                Text(prepared.totalFuelCostText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.totalFuelCostText)
            }

            LabeledContent("Fill-Ups") {
                Text(prepared.fuelFillCountText)
                    .lineLimit(1)
                    .openDiffNumeric()
                    .animation(.snappy, value: prepared.fuelFillCountText)
            }
        }
    }

    @ViewBuilder
    private func segmentsSection(_ segments: [PreparedFuelSegmentRow]) -> some View {
        if !segments.isEmpty {
            Section("Full-to-Full Segments") {
                ForEach(segments) { segment in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(segment.dateRangeText)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .openDiffNumeric()
                            Spacer()
                            Text(segment.economyText)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .openDiffNumeric()
                                .layoutPriority(1)
                        }

                        HStack(spacing: 12) {
                            Text(segment.distanceText)
                                .lineLimit(1)
                            Text(segment.volumeText)
                                .lineLimit(1)
                            Text(segment.costText)
                                .lineLimit(1)
                            if let fillCountText = segment.fillCountText {
                                Text(fillCountText)
                                    .lineLimit(1)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .openDiffNumeric()
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    @ViewBuilder
    private func entriesSection(_ rows: [PreparedFuelRow]) -> some View {
        Section("Fuel Log") {
            if rows.isEmpty {
                ContentUnavailableView(
                    "No Fuel Entries",
                    systemImage: "fuelpump",
                    description: Text("Tap + to log a fill-up or import LubeLogger gas records.")
                )
            } else {
                ForEach(rows) { row in
                    Button {
                        if let entry = store.fuelEntry(id: row.id) {
                            editingFuelEntry = FuelEntrySheetItem(entry: entry)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Text(row.dateText)
                                    .font(.headline)
                                    .lineLimit(1)
                                    .openDiffNumeric()
                                Spacer()
                                Text(row.costText)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .openDiffNumeric()
                            }

                            HStack(spacing: 12) {
                                if let odometerText = row.odometerText {
                                    Text(odometerText)
                                        .lineLimit(1)
                                }
                                Text(row.volumeText)
                                    .lineLimit(1)
                                if let unitPriceText = row.unitPriceText {
                                    Text(unitPriceText)
                                        .lineLimit(1)
                                }
                            }
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .openDiffNumeric()

                            if row.isPartial || row.missedFillUp || row.notes != nil {
                                HStack(spacing: 8) {
                                    if row.isPartial {
                                        StatusPill(text: "Partial", color: .orange)
                                    }
                                    if row.missedFillUp {
                                        StatusPill(text: "Missed Fill-Up", color: .red)
                                    }
                                    if let notes = row.notes {
                                        Text(notes)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            Task {
                                await store.deleteFuelEntry(id: row.id)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }

                        Button {
                            if let entry = store.fuelEntry(id: row.id) {
                                editingFuelEntry = FuelEntrySheetItem(entry: entry)
                            }
                        } label: {
                            Label("Edit", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            if let entry = store.fuelEntry(id: row.id) {
                                editingFuelEntry = FuelEntrySheetItem(entry: entry)
                            }
                        } label: {
                            Label("Edit Fill-Up", systemImage: "pencil")
                        }

                        Button(role: .destructive) {
                            Task {
                                await store.deleteFuelEntry(id: row.id)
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

private struct AddFuelEntrySheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicleId: Int64
    let existingEntry: FuelEntry?

    @State private var date: String
    @State private var odometerText: String
    @State private var fuelText: String
    @State private var costText: String
    @State private var isFullTank: Bool
    @State private var missedFillUp: Bool
    @State private var notes: String
    @State private var isSaving: Bool = false
    @State private var hasAttemptedSave: Bool = false
    @State private var inlineError: String?
    @State private var isShowingScanner = false
    @State private var scannedDraft: ScannedFuelDraft?
    @State private var candidateTarget: OcrCandidateRole = .total
    @State private var isOdometerFocused: Bool = false
    @State private var isFuelFocused: Bool = false
    @State private var isCostFocused: Bool = false
    @FocusState private var isNotesFocused: Bool
    #if DEBUG
    @State private var copiedDebugLayoutJson = false
    #endif

    init(vehicleId: Int64, existingEntry: FuelEntry? = nil) {
        self.vehicleId = vehicleId
        self.existingEntry = existingEntry
        _date = State(initialValue: existingEntry?.date ?? todayIsoDate())
        _odometerText = State(initialValue: existingEntry?.odometer.map(String.init) ?? "")
        _fuelText = State(initialValue: existingEntry.map { Formatting.milliunits($0.fuelMilliunits) } ?? "")
        _costText = State(initialValue: existingEntry.map { Formatting.editableDollars(fromCents: $0.costCents) } ?? "")
        _isFullTank = State(initialValue: existingEntry?.isFullTank ?? true)
        _missedFillUp = State(initialValue: existingEntry?.missedFillUp ?? false)
        _notes = State(initialValue: existingEntry?.notes ?? "")
    }

    private var currentCostCents: Int64? {
        let trimmedCost = costText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCost.isEmpty else { return nil }
        return Formatting.parseCurrencyToCents(trimmedCost)
    }

    private var currentFuelMilliunits: Int64? {
        Formatting.parseDecimalToMilliunits(fuelText)
    }

    private var odometerValidationError: String? {
        let trimmed = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let parsed = Formatting.parseOdometer(trimmed), parsed >= 0 else {
            return "Enter a valid whole number"
        }
        return nil
    }

    private var fuelValidationError: String? {
        let trimmed = fuelText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Required"
        }
        guard let parsed = Formatting.parseDecimalToMilliunits(trimmed), parsed > 0 else {
            return "Enter a valid fuel quantity"
        }
        return nil
    }

    private var costValidationError: String? {
        let trimmed = costText.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "Required"
        }
        guard let parsed = Formatting.parseCurrencyToCents(trimmed), parsed >= 0 else {
            return "Enter a valid amount (e.g., 42.50)"
        }
        return nil
    }

    private var liveEffectivePriceMilliunits: Int64? {
        guard let cents = currentCostCents,
              let volume = currentFuelMilliunits else {
            return nil
        }
        return Formatting.effectiveUnitPriceMilliunits(
            totalCostCents: cents,
            volumeMilliunits: volume
        )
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

                if SmartFuelOcrSolver.isAppleIntelligenceAvailable {
                    Section("Receipt / Pump OCR") {
                        Button {
                            isNotesFocused = false
                            dismissKeyboard()
                            isShowingScanner = true
                        } label: {
                            Label("Scan Pump or Receipt", systemImage: "camera.viewfinder")
                        }

                        if let scannedDraft {
                            scanStatusRow(for: scannedDraft)

                            if !scannedDraft.detectedCandidates.isEmpty {
                                OcrCandidateChipsBar(
                                    candidates: scannedDraft.detectedCandidates,
                                    selectedTarget: $candidateTarget,
                                    currentTotalCents: currentCostCents,
                                    currentVolumeMilliunits: currentFuelMilliunits
                                ) { candidate, role in
                                    assignCandidate(candidate, to: role)
                                }
                            }

                            #if DEBUG
                            if !scannedDraft.ocrBlocks.isEmpty {
                                Button {
                                    copiedDebugLayoutJson = DebugOcrLayoutExporter.copyToPasteboard(
                                        blocks: scannedDraft.ocrBlocks
                                    )
                                } label: {
                                    Label(
                                        copiedDebugLayoutJson ? "Copied OCR Layout JSON" : "Copy OCR Layout JSON",
                                        systemImage: copiedDebugLayoutJson ? "checkmark.circle.fill" : "doc.on.doc"
                                    )
                                }
                            }
                            #endif
                        }
                    }
                }

                Section("Fill-Up Details") {
                    IsoDatePickerRow(
                        title: "Date",
                        isoDate: $date,
                        badge: scannedDraft?.dateSource
                    )

                    badgedFieldRow(
                        label: "Odometer (Optional)",
                        placeholder: "Optional (e.g., 45120)",
                        text: $odometerText,
                        keyboardType: .numberPad,
                        isFocused: $isOdometerFocused,
                        badge: nil,
                        isInvalid: hasAttemptedSave && odometerValidationError != nil,
                        validationMessage: odometerValidationError
                    )
                    badgedFieldRow(
                        label: "Fuel Consumed (gal)",
                        placeholder: "e.g., 12.450",
                        text: $fuelText,
                        keyboardType: .decimalPad,
                        isFocused: $isFuelFocused,
                        badge: scannedDraft?.volumeSource,
                        isInvalid: hasAttemptedSave && fuelValidationError != nil,
                        validationMessage: fuelValidationError
                    )
                    badgedFieldRow(
                        label: "Total Cost ($)",
                        placeholder: "e.g., 42.50",
                        text: $costText,
                        keyboardType: .decimalPad,
                        isFocused: $isCostFocused,
                        badge: scannedDraft?.totalCostSource,
                        isInvalid: hasAttemptedSave && costValidationError != nil,
                        validationMessage: costValidationError
                    )

                    if let effectivePrice = liveEffectivePriceMilliunits {
                        LabeledContent {
                            Text("$\(Formatting.milliunits(effectivePrice)) /gal")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .openDiffNumeric()
                        } label: {
                            HStack(spacing: 6) {
                                Text("Effective $/Gal")
                                ScanFieldBadge(kind: .calculated)
                            }
                        }
                    }
                }

                Section("Chain Flags") {
                    Toggle("Full Tank Fill-Up", isOn: $isFullTank)
                    Toggle("Missed Previous Fill-Up", isOn: $missedFillUp)
                }

                Section("Notes (Optional)") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Notes")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("Station, fuel grade, or trip notes", text: $notes, axis: .vertical)
                            .lineLimit(2...)
                            .focused($isNotesFocused)
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .openDiffDismissKeyboardOnTap()
            .navigationTitle(existingEntry == nil ? "Log Fuel" : "Edit Fuel")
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
            .fullScreenCover(isPresented: $isShowingScanner) {
                ReceiptScannerSheet { draft in
                    applyScannedDraft(draft)
                }
            }
        }
    }

    private func clearFocus() {
        isOdometerFocused = false
        isFuelFocused = false
        isCostFocused = false
        isNotesFocused = false
        dismissKeyboard()
    }

    @ViewBuilder
    private func badgedFieldRow(
        label: String,
        placeholder: String,
        text: Binding<String>,
        keyboardType: UIKeyboardType,
        isFocused: Binding<Bool>,
        badge: ScanFieldBadgeKind?,
        isInvalid: Bool,
        validationMessage: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if let badge {
                    ScanFieldBadge(kind: badge)
                }
            }
            NumericTextField(
                placeholder: placeholder,
                text: text,
                keyboardType: keyboardType,
                isFocused: isFocused
            )
            .openDiffNumeric()
        }
        .padding(.vertical, 2)
        .openDiffValidationHighlight(
            isInvalid: isInvalid,
            message: validationMessage
        )
    }

    @ViewBuilder
    private func scanStatusRow(for draft: ScannedFuelDraft) -> some View {
        let receipt = draft.receipt
        HStack(spacing: 8) {
            if receipt.totalCostCents != nil && receipt.volumeMilliunits != nil {
                Label("Total & Gallons Applied", systemImage: "checkmark.seal.fill")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.green)
                    .lineLimit(1)
            } else {
                Label("Partial Scan — Review Numbers", systemImage: "doc.text.viewfinder")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func assignCandidate(_ candidate: OcrNumberCandidate, to role: OcrCandidateRole) {
        OpenDiffHaptics.selection()
        switch role {
        case .total:
            if let text = candidate.editableDollarsText {
                costText = text
            }
        case .gallons:
            if let text = candidate.editableMilliunitsText {
                fuelText = text
            }
        }
    }

    private func applyScannedDraft(_ draft: ScannedFuelDraft) {
        inlineError = nil
        scannedDraft = draft
        #if DEBUG
        copiedDebugLayoutJson = false
        #endif

        let receipt = draft.receipt
        if let scannedDate = receipt.date, Formatting.parseIsoDate(scannedDate) != nil {
            date = scannedDate
        }
        if let volumeMilliunits = receipt.volumeMilliunits {
            fuelText = Formatting.milliunits(volumeMilliunits)
        }
        if let totalCostCents = receipt.totalCostCents {
            costText = Formatting.editableDollars(fromCents: totalCostCents)
        }
        if notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let stationName = draft.stationName, !stationName.isEmpty {
            notes = stationName
        }
    }

    private func save() {
        guard !isSaving else { return }
        inlineError = nil

        if odometerValidationError != nil || fuelValidationError != nil || costValidationError != nil {
            hasAttemptedSave = true
            isNotesFocused = false
            isOdometerFocused = false
            isFuelFocused = false
            isCostFocused = false
            if odometerValidationError != nil {
                isOdometerFocused = true
            } else if fuelValidationError != nil {
                isFuelFocused = true
            } else {
                isCostFocused = true
            }
            OpenDiffHaptics.warning()
            return
        }

        let trimmedOdometer = odometerText.trimmingCharacters(in: .whitespacesAndNewlines)
        let odometer: Int64? = trimmedOdometer.isEmpty ? nil : Formatting.parseOdometer(trimmedOdometer)

        guard let fuelMilliunits = Formatting.parseDecimalToMilliunits(fuelText), fuelMilliunits > 0,
              let costCents = Formatting.parseCurrencyToCents(costText), costCents >= 0 else {
            hasAttemptedSave = true
            OpenDiffHaptics.warning()
            return
        }

        clearFocus()

        let trimmedDate = date.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNotes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalNotes = trimmedNotes.isEmpty ? nil : trimmedNotes
        let isFullTankValue = isFullTank
        let missedFillUpValue = missedFillUp

        isSaving = true
        Task { @MainActor in
            do {
                if let existingEntry {
                    try await store.updateFuelEntry(
                        id: existingEntry.id,
                        input: UpdateFuelEntry(
                            date: trimmedDate,
                            odometer: odometer,
                            fuelMilliunits: fuelMilliunits,
                            costCents: costCents,
                            isFullTank: isFullTankValue,
                            missedFillUp: missedFillUpValue,
                            notes: finalNotes
                        )
                    )
                } else {
                    try await store.createFuelEntry(
                        NewFuelEntry(
                            vehicleId: vehicleId,
                            date: trimmedDate,
                            odometer: odometer,
                            fuelMilliunits: fuelMilliunits,
                            costCents: costCents,
                            isFullTank: isFullTankValue,
                            missedFillUp: missedFillUpValue,
                            notes: finalNotes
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
