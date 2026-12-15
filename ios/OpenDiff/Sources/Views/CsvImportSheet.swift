import OpenDiffKit
import SwiftUI
import UniformTypeIdentifiers

private enum ImportKindSelection: String, CaseIterable, Identifiable {
    case auto = "Auto-Detect"
    case service = "Service (service.csv)"
    case repair = "Repairs (repairs.csv)"
    case odometer = "Odometer"
    case fuel = "Fuel / Gas"
    case rule = "Maintenance Rules"
    case upgrade = "Modifications / Upgrades"

    var id: String { rawValue }

    var ffiKind: ImportKind? {
        switch self {
        case .auto:
            return nil
        case .service:
            return .service
        case .repair:
            return .repair
        case .odometer:
            return .odometer
        case .fuel:
            return .fuel
        case .rule:
            return .rule
        case .upgrade:
            return .upgrade
        }
    }
}

private struct StagedCsvFile {
    let stagingDirectoryURL: URL
    let stagedFileURL: URL
    let fileName: String
    let headerColumns: [String]
    let dataRowCount: Int
    let autoDetectedKind: ImportKind?
}

struct CsvImportSheet: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.dismiss) private var dismiss

    let vehicle: Vehicle

    @State private var selection: ImportKindSelection = .auto
    @State private var stagedFile: StagedCsvFile?
    @State private var isPresentingFileImporter = false
    @State private var isImporting = false
    @State private var importSummary: ImportSummary?
    @State private var inlineError: String?

    private var activeImportKind: ImportKind? {
        if let explicit = selection.ffiKind {
            return explicit
        }
        return stagedFile?.autoDetectedKind
    }

    private var activeKindLabel: String {
        activeImportKind.map(Formatting.importKindTitle) ?? "Unrecognized"
    }

    private var importButtonTitle: String {
        if let activeImportKind {
            return "Import \(Formatting.importKindTitle(activeImportKind))"
        }
        return "Import CSV"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Target Vehicle") {
                    Text(Formatting.vehicleTitle(vehicle))
                        .font(.headline)
                }

                Section("LubeLogger Export Type") {
                    Picker("CSV Type", selection: $selection) {
                        ForEach(ImportKindSelection.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }

                    Button {
                        inlineError = nil
                        isPresentingFileImporter = true
                    } label: {
                        Label(
                            stagedFile == nil ? "Choose CSV File" : "Change CSV File",
                            systemImage: "doc.badge.plus"
                        )
                    }
                    .disabled(isImporting)
                }

                if let stagedFile {
                    Section("File Preview") {
                        LabeledContent("File", value: stagedFile.fileName)
                        LabeledContent("Rows") {
                            Text("\(stagedFile.dataRowCount)")
                                .openDiffNumeric()
                        }
                        LabeledContent("Active Import Kind") {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(activeKindLabel)
                                    .foregroundStyle(activeImportKind == nil ? .orange : .primary)
                                Text(selection == .auto ? "Auto-Detected" : "Manual Override")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !stagedFile.headerColumns.isEmpty {
                            LabeledContent("Columns") {
                                Text(stagedFile.headerColumns.joined(separator: ", "))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.trailing)
                                    .lineLimit(2)
                            }
                        }

                        Button {
                            importStagedFile()
                        } label: {
                            HStack(spacing: 8) {
                                if isImporting {
                                    ProgressView()
                                }
                                Text(isImporting ? "Importing…" : importButtonTitle)
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(isImporting || activeImportKind == nil)
                    }
                }

                if let importSummary {
                    Section("Import Result") {
                        LabeledContent("Imported Kind", value: Formatting.importKindTitle(importSummary.kind))
                        LabeledContent("Imported") {
                            Text("\(importSummary.importedCount)")
                                .openDiffNumeric()
                        }
                        LabeledContent("Skipped Duplicates") {
                            Text("\(importSummary.skippedDuplicates)")
                                .openDiffNumeric()
                        }
                    }
                }

                if let inlineError {
                    Section("Import Error") {
                        Text(inlineError)
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }
            }
            .openDiffDismissKeyboardOnTap()
            .navigationTitle("LubeLogger Import")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: selection) {
                importSummary = nil
                inlineError = nil
            }
            .onDisappear {
                cleanupStagedFile()
            }
            .fileImporter(
                isPresented: $isPresentingFileImporter,
                allowedContentTypes: [.commaSeparatedText, .plainText],
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
        }
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        inlineError = nil
        importSummary = nil
        switch result {
        case let .success(urls):
            guard let url = urls.first, !isImporting else { return }
            stageSelectedFile(url)
        case let .failure(error):
            inlineError = store.describeError(error)
        }
    }

    private func stageSelectedFile(_ fileURL: URL) {
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try Data(contentsOf: fileURL)
            let fileName = fileURL.lastPathComponent
            let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
            let nonEmptyLines = text
                .split(whereSeparator: \.isNewline)
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            guard let headerLine = nonEmptyLines.first else {
                inlineError = "Selected CSV file is empty."
                return
            }

            let headers = Self.parseCsvHeaderColumns(headerLine)
            let detectedKind = Self.detectImportKind(headers: headers, fileName: fileName)
            let dataRowCount = max(0, nonEmptyLines.count - 1)

            let stagingDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("OpenDiffCsvImport-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(
                at: stagingDir,
                withIntermediateDirectories: true
            )
            let stagedURL = stagingDir.appendingPathComponent(fileName)
            try data.write(to: stagedURL, options: .atomic)

            cleanupStagedFile()
            stagedFile = StagedCsvFile(
                stagingDirectoryURL: stagingDir,
                stagedFileURL: stagedURL,
                fileName: fileName,
                headerColumns: headers,
                dataRowCount: dataRowCount,
                autoDetectedKind: detectedKind
            )
        } catch {
            inlineError = store.describeError(error)
        }
    }

    private func importStagedFile() {
        guard let stagedFile, !isImporting else { return }
        inlineError = nil
        let selectedKind = selection.ffiKind
        isImporting = true

        Task { @MainActor in
            defer { isImporting = false }
            do {
                importSummary = try await store.importLubeLoggerCsvFile(
                    vehicleId: vehicle.id,
                    fileURL: stagedFile.stagedFileURL,
                    kindOverride: selectedKind
                )
                OpenDiffHaptics.success()
            } catch {
                importSummary = nil
                inlineError = store.describeError(error)
                OpenDiffHaptics.error()
            }
        }
    }

    private func cleanupStagedFile() {
        if let dir = stagedFile?.stagingDirectoryURL {
            try? FileManager.default.removeItem(at: dir)
        }
        stagedFile = nil
    }

    private static func parseCsvHeaderColumns(_ line: String) -> [String] {
        var columns: [String] = []
        var current = ""
        var insideQuotes = false
        for ch in line {
            if ch == "\"" {
                insideQuotes.toggle()
            } else if ch == "," && !insideQuotes {
                let cleaned = current
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
                if !cleaned.isEmpty {
                    columns.append(cleaned)
                }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let trailing = current
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
        if !trailing.isEmpty {
            columns.append(trailing)
        }
        return columns
    }

    private static func normalizeHeader(_ raw: String) -> String {
        let stripped = raw
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{feff}"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(
            stripped.lowercased().filter { $0 != " " && $0 != "_" && $0 != "-" }
        )
    }

    private static func detectImportKind(headers: [String], fileName: String) -> ImportKind? {
        let normalized = Set(headers.map(normalizeHeader).filter { !$0.isEmpty })
        guard !normalized.isEmpty else { return nil }

        let fuelKeys: Set<String> = [
            "fuelconsumed", "gallons", "liters", "fuel", "volume", "quantity",
            "isfilltofull", "isfulltank"
        ]
        if !normalized.isDisjoint(with: fuelKeys) {
            return .fuel
        }

        let ruleKeys: Set<String> = [
            "intervalodometer", "odometerinterval", "mileageinterval",
            "intervaldays", "daysinterval", "dayinterval",
            "lastcompleteddate", "lastcompletedodometer"
        ]
        if !normalized.isDisjoint(with: ruleKeys) {
            return .rule
        }

        let upgradeKeys: Set<String> = [
            "brand", "manufacturer", "partname", "installdate", "installodometer"
        ]
        if !normalized.isDisjoint(with: upgradeKeys) {
            return .upgrade
        }

        let serviceKeys: Set<String> = [
            "description", "service", "title", "item",
            "cost", "price", "amount", "totalcost"
        ]
        if !normalized.isDisjoint(with: serviceKeys) {
            return fileName.lowercased().contains("repair") ? .repair : .service
        }

        let odometerKeys: Set<String> = ["odometer", "mileage", "initialodometer"]
        if normalized.contains("date") && !normalized.isDisjoint(with: odometerKeys) {
            return .odometer
        }

        return nil
    }
}
