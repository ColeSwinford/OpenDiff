import OpenDiffKit
import SwiftUI
import UniformTypeIdentifiers

struct DataManagementView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @State private var isShowingCsvImporter = false
    @State private var isShowingJsonImporter = false
    @State private var pendingJsonRestoreURL: URL?
    @State private var isConfirmingJsonRestore = false
    @State private var isShowingExportSheet = false
    @State private var isImportingJson = false
    @State private var jsonImportError: String?

    var body: some View {
        List {
            importSection
            exportSection
            storageEngineFooterSection
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Import, Backup & Export")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .sheet(isPresented: $isShowingCsvImporter) {
            if let vehicle = store.selectedVehicle {
                CsvImportSheet(vehicle: vehicle)
            }
        }
        .sheet(isPresented: $isShowingExportSheet) {
            if let vehicle = store.selectedVehicle,
               let prepared = store.preparedVehicleState {
                VehicleExportSheet(
                    vehicle: vehicle,
                    vehicleTitle: prepared.vehicleTitle,
                    currentOdometerText: prepared.currentOdometerText ?? "Not recorded",
                    recordsSummaryText: "\(prepared.serviceRows.count) service, \(prepared.modRows.count) mods, \(prepared.maintenanceRows.count) rules",
                    totalBuildCostText: prepared.totalBuildCostText
                )
            }
        }
        .fileImporter(
            isPresented: $isShowingJsonImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleJsonFileSelection(result)
        }
        .alert("Restore JSON Backup?", isPresented: $isConfirmingJsonRestore) {
            Button("Restore", role: .destructive) {
                if let url = pendingJsonRestoreURL {
                    pendingJsonRestoreURL = nil
                    performJsonBackupRestore(url: url)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingJsonRestoreURL = nil
            }
        } message: {
            let filename = pendingJsonRestoreURL?.lastPathComponent ?? "backup.json"
            Text("Restoring \"\(filename)\" will import vehicles, service history, fuel logs, modifications, and maintenance rules into your database. Matching entries are deduplicated.")
        }
    }

    @ViewBuilder
    private var importSection: some View {
        Section {
            if let prepared = store.preparedVehicleState {
                Button {
                    isShowingCsvImporter = true
                } label: {
                    Label(prepared.importCsvTitle, systemImage: "square.and.arrow.down")
                        .lineLimit(1)
                }
            } else {
                Text("Select or add a vehicle in Garage to import LubeLogger CSV exports.")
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

            if let summary = store.lastImportSummary,
               let summaryTitle = store.lastImportSummaryTitle {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summaryTitle)
                        .font(.subheadline.weight(.medium))
                    Text("Imported \(summary.importedCount), skipped \(summary.skippedDuplicates) duplicate(s).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .openDiffNumeric()
                }
            }

            if let jsonSummary = store.lastJsonImportSummary {
                VStack(alignment: .leading, spacing: 4) {
                    Text(
                        jsonSummary.createdVehicle
                            ? "Restored New Vehicle (#\(jsonSummary.vehicleId))"
                            : "Merged JSON into Vehicle #\(jsonSummary.vehicleId)"
                    )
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
        } header: {
            Text("Import & Restore")
        } footer: {
            Text("Supports LubeLogger CSV imports (fuel, service, repairs, upgrades, odometer) and full OpenDiff JSON vehicle backups.")
        }
    }

    @ViewBuilder
    private var exportSection: some View {
        Section("Export & Backups") {
            if let prepared = store.preparedVehicleState {
                Button {
                    isShowingExportSheet = true
                } label: {
                    Label("Export Data or Build Sheet", systemImage: "square.and.arrow.up")
                }

                Text(prepared.exportSheetDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Select or add a vehicle in Garage to export PDF, Markdown, JSON backup, Unified CSV, or LubeLogger CSVs.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var storageEngineFooterSection: some View {
        Section {
            LabeledContent("Storage", value: store.storageLocation?.rawValue ?? "Initializing…")
                .font(.footnote)
            if let pragmas = store.pragmaStatus {
                LabeledContent("Journal Mode", value: pragmas.journalMode.uppercased())
                    .font(.footnote)
                LabeledContent("Synchronous", value: pragmas.synchronous == 2 ? "FULL (2)" : "\(pragmas.synchronous)")
                    .font(.footnote)
                LabeledContent("Foreign Keys", value: pragmas.foreignKeys ? "ON" : "OFF")
                    .font(.footnote)
                LabeledContent("Schema Version") {
                    Text("v\(pragmas.userVersion)")
                        .openDiffNumeric()
                }
                .font(.footnote)
            }
            if let path = store.databaseURL?.path {
                Text(path)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Storage & Engine")
        } footer: {
            Text("iCloud-safe SQLite DELETE journal mode with synchronous FULL integrity guarantees.")
        }
        .foregroundStyle(.secondary)
    }

    private func handleJsonFileSelection(_ result: Result<[URL], Error>) {
        jsonImportError = nil
        switch result {
        case let .success(urls):
            guard !isImportingJson, let url = urls.first else { return }
            pendingJsonRestoreURL = url
            isConfirmingJsonRestore = true
        case let .failure(error):
            jsonImportError = store.describeError(error)
            OpenDiffHaptics.error()
        }
    }

    private func performJsonBackupRestore(url: URL) {
        guard !isImportingJson else { return }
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
    let vehicleTitle: String
    let currentOdometerText: String
    let recordsSummaryText: String
    let totalBuildCostText: String
    private let fileSlug: String

    @State private var selectedFormat: VehicleExportFormat = .pdf
    @State private var exportedContent: String = ""
    @State private var exportedByteCount: Int = 0
    @State private var exportedFileURLs: [URL] = []
    @State private var isExporting: Bool = false
    @State private var inlineError: String?

    init(
        vehicle: Vehicle,
        vehicleTitle: String,
        currentOdometerText: String,
        recordsSummaryText: String,
        totalBuildCostText: String
    ) {
        self.vehicle = vehicle
        self.vehicleTitle = vehicleTitle
        self.currentOdometerText = currentOdometerText
        self.recordsSummaryText = recordsSummaryText
        self.totalBuildCostText = totalBuildCostText

        let base = vehicleTitle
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
        self.fileSlug = collapsed.isEmpty ? "vehicle-\(vehicle.id)" : collapsed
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
                    Text(vehicleTitle)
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
                                    Text(currentOdometerText)
                                        .openDiffNumeric()
                                }
                                LabeledContent("Records Included") {
                                    Text(recordsSummaryText)
                                        .openDiffNumeric()
                                }
                                LabeledContent("Total Build Spend") {
                                    Text(totalBuildCostText)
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
            .scrollDismissesKeyboard(.interactively)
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
