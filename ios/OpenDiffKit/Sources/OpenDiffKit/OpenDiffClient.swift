import Foundation

public final class OpenDiffClient {
    public static let defaultVehicleIcon = "sedan"
    public static let defaultVehicleColorHex = "#1C1C1E"

    public let database: OpenDiffDatabase

    public private(set) var vehicles: [Vehicle] = []
    public private(set) var selectedVehicleId: Int64?
    public private(set) var activeVehicleSnapshot: VehicleDashboardSnapshot?
    public private(set) var currentOdometer: Int64?
    public private(set) var serviceRecords: [ServiceRecord] = []
    public private(set) var odometerEntries: [OdometerEntry] = []
    public private(set) var fuelEntries: [FuelEntry] = []
    public private(set) var maintenanceEvaluations: [MaintenanceEvaluation] = []
    public private(set) var fuelEconomyStats: FuelEconomyStats?
    public private(set) var modifications: [Modification] = []
    public private(set) var buildCostSummary: BuildCostSummary?
    public private(set) var lastImportSummary: ImportSummary?
    public private(set) var pragmaStatus: PragmaStatus?

    public var selectedVehicle: Vehicle? {
        vehicles.first { $0.id == selectedVehicleId }
    }

    public var bootstrapSnapshot: AppBootstrapSnapshot {
        AppBootstrapSnapshot(vehicles: vehicles, activeSnapshot: activeVehicleSnapshot)
    }

    public init(
        database: OpenDiffDatabase,
        preferredVehicleId: Int64? = nil,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws {
        self.database = database
        try refreshAll(preferredVehicleId: preferredVehicleId, referenceDate: referenceDate)
    }

    public convenience init(
        path: String,
        preferredVehicleId: Int64? = nil,
        referenceDate: String = todayIsoDate()
    ) throws {
        try self.init(
            database: try OpenDiffDatabase.open(path: path),
            preferredVehicleId: preferredVehicleId,
            referenceDate: referenceDate
        )
    }

    public static func openInMemory(
        preferredVehicleId: Int64? = nil,
        referenceDate: String = todayIsoDate()
    ) throws -> OpenDiffClient {
        try OpenDiffClient(
            database: try OpenDiffDatabase.openInMemory(),
            preferredVehicleId: preferredVehicleId,
            referenceDate: referenceDate
        )
    }

    // MARK: - Receipt / Pump OCR Parsing

    public static func parseFuelReceipt(_ rawText: String) -> ParsedFuelReceipt {
        OpenDiffKit.parseFuelReceipt(rawText: rawText)
    }

    public static func parseFuelReceiptBlocks(_ blocks: [OcrTextBlock]) -> ParsedFuelReceipt {
        OpenDiffKit.parseFuelReceiptBlocks(blocks: blocks)
    }

    public static func effectiveUnitPriceMilliunits(
        totalCostCents: Int64,
        volumeMilliunits: Int64
    ) -> Int64? {
        OpenDiffKit.effectiveUnitPriceMilliunits(
            totalCostCents: totalCostCents,
            volumeMilliunits: volumeMilliunits
        )
    }

    // MARK: - Snapshot Application & Refresh

    public func apply(_ snapshot: AppBootstrapSnapshot) {
        vehicles = snapshot.vehicles
        if let active = snapshot.activeSnapshot {
            applyVehicleSnapshot(active)
        } else {
            clearSelectedVehicleState()
        }
    }

    private func applyVehicleSnapshot(_ active: VehicleDashboardSnapshot) {
        selectedVehicleId = active.vehicle.id
        activeVehicleSnapshot = active
        if let index = vehicles.firstIndex(where: { $0.id == active.vehicle.id }) {
            vehicles[index] = active.vehicle
        }
        currentOdometer = active.currentOdometer
        maintenanceEvaluations = active.maintenanceStatuses
        fuelEconomyStats = active.fuelStats
        fuelEntries = active.fuelEntries
        serviceRecords = active.serviceRecords
        odometerEntries = active.odometerEntries
        modifications = active.modifications
        buildCostSummary = active.buildCostSummary
    }

    private func clearSelectedVehicleState() {
        selectedVehicleId = nil
        activeVehicleSnapshot = nil
        currentOdometer = nil
        serviceRecords = []
        odometerEntries = []
        fuelEntries = []
        maintenanceEvaluations = []
        fuelEconomyStats = nil
        modifications = []
        buildCostSummary = nil
    }

    @discardableResult
    public func currentBootstrapSnapshot(referenceDate: String = todayIsoDate()) throws -> AppBootstrapSnapshot {
        let snapshot = try database.getAppSnapshotAsOf(
            activeVehicleId: selectedVehicleId,
            referenceDate: referenceDate
        )
        apply(snapshot)
        return snapshot
    }

    public func allVehicleMaintenanceEvaluations(
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> [Int64: [MaintenanceEvaluation]] {
        var result: [Int64: [MaintenanceEvaluation]] = [:]
        result.reserveCapacity(vehicles.count)
        for vehicle in vehicles {
            if vehicle.id == selectedVehicleId {
                result[vehicle.id] = maintenanceEvaluations
            } else if let evaluations = try? database.evaluateMaintenance(
                vehicleId: vehicle.id,
                referenceDate: referenceDate,
                odometerOverride: nil
            ) {
                result[vehicle.id] = evaluations
            }
        }
        return result
    }

    public func allVehicleOdometerTexts() -> [Int64: String] {
        var result: [Int64: String] = [:]
        result.reserveCapacity(vehicles.count)
        for vehicle in vehicles {
            if vehicle.id == selectedVehicleId {
                if let currentOdometer {
                    result[vehicle.id] = Formatting.odometer(currentOdometer)
                }
            } else if let odometer = try? database.currentOdometer(vehicleId: vehicle.id) {
                result[vehicle.id] = Formatting.odometer(odometer)
            }
        }
        return result
    }

    // MARK: - Selection & Refresh

    public func selectVehicle(_ vehicleId: Int64?, referenceDate: String = Formatting.todayIsoDateString()) throws {
        if let vehicleId {
            guard vehicles.contains(where: { $0.id == vehicleId }) else {
                throw FfiError.NotFound(entity: "Vehicle", id: vehicleId)
            }
        }
        selectedVehicleId = vehicleId
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    public func refreshAll(
        preferredVehicleId: Int64? = nil,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws {
        let targetVehicleId = preferredVehicleId ?? selectedVehicleId
        let snapshot = try database.getAppSnapshotAsOf(
            activeVehicleId: targetVehicleId,
            referenceDate: referenceDate
        )
        apply(snapshot)
        if pragmaStatus == nil {
            pragmaStatus = try database.pragmaStatus()
        }
    }

    public func refreshSelectedVehicleData(referenceDate: String = todayIsoDate()) throws {
        guard let vehicleId = selectedVehicleId else {
            clearSelectedVehicleState()
            return
        }

        let snapshot = try database.getVehicleSnapshotAsOf(
            vehicleId: vehicleId,
            referenceDate: referenceDate
        )
        applyVehicleSnapshot(snapshot)
    }

    // MARK: - Vehicle CRUD

    @discardableResult
    public func createVehicle(
        _ input: NewVehicle,
        referenceDate: String = todayIsoDate()
    ) throws -> Vehicle {
        let created = try database.createVehicle(input: input)
        selectedVehicleId = created.id
        try refreshAll(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func updateVehicle(
        id: Int64,
        input: UpdateVehicle,
        referenceDate: String = todayIsoDate()
    ) throws -> Vehicle {
        let updated = try database.updateVehicle(id: id, input: input)
        try refreshAll(referenceDate: referenceDate)
        return updated
    }

    public func deleteVehicle(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteVehicle(id: id)
        try refreshAll(referenceDate: referenceDate)
    }

    // MARK: - Maintenance Rules

    @discardableResult
    public func createMaintenanceRule(
        _ input: NewMaintenanceRule,
        referenceDate: String = todayIsoDate()
    ) throws -> MaintenanceRule {
        let created = try database.createMaintenanceRule(input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func updateMaintenanceRule(
        id: Int64,
        input: UpdateMaintenanceRule,
        referenceDate: String = todayIsoDate()
    ) throws -> MaintenanceRule {
        let updated = try database.updateMaintenanceRule(id: id, input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return updated
    }

    public func deleteMaintenanceRule(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteMaintenanceRule(id: id)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    // MARK: - Fuel Entries

    @discardableResult
    public func createFuelEntry(
        _ input: NewFuelEntry,
        referenceDate: String = todayIsoDate()
    ) throws -> FuelEntry {
        let created = try database.createFuelEntry(input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func updateFuelEntry(
        id: Int64,
        input: UpdateFuelEntry,
        referenceDate: String = todayIsoDate()
    ) throws -> FuelEntry {
        let updated = try database.updateFuelEntry(id: id, input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return updated
    }

    public func deleteFuelEntry(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteFuelEntry(id: id)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    // MARK: - Service Records

    @discardableResult
    public func createServiceRecord(
        _ input: NewServiceRecord,
        referenceDate: String = todayIsoDate()
    ) throws -> ServiceRecord {
        let created = try database.createServiceRecord(input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func updateServiceRecord(
        id: Int64,
        input: UpdateServiceRecord,
        referenceDate: String = todayIsoDate()
    ) throws -> ServiceRecord {
        let updated = try database.updateServiceRecord(id: id, input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return updated
    }

    public func deleteServiceRecord(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteServiceRecord(id: id)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    // MARK: - Odometer Entries

    @discardableResult
    public func createOdometerEntry(
        _ input: NewOdometerEntry,
        referenceDate: String = todayIsoDate()
    ) throws -> OdometerEntry {
        let created = try database.createOdometerEntry(input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func updateOdometerEntry(
        id: Int64,
        input: UpdateOdometerEntry,
        referenceDate: String = todayIsoDate()
    ) throws -> OdometerEntry {
        let updated = try database.updateOdometerEntry(id: id, input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return updated
    }

    public func deleteOdometerEntry(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteOdometerEntry(id: id)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    // MARK: - Modifications & Build Log

    @discardableResult
    public func createModification(
        _ input: NewModification,
        referenceDate: String = todayIsoDate()
    ) throws -> Modification {
        let created = try database.createModification(input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return created
    }

    @discardableResult
    public func createModificationWithRule(
        _ input: NewModification,
        linkedRule: NewLinkedMaintenanceRule? = nil,
        referenceDate: String = todayIsoDate()
    ) throws -> LinkedModificationResult {
        let result = try database.createModificationWithRule(
            input: input,
            linkedRule: linkedRule
        )
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return result
    }

    @discardableResult
    public func updateModification(
        id: Int64,
        input: UpdateModification,
        referenceDate: String = todayIsoDate()
    ) throws -> Modification {
        let updated = try database.updateModification(id: id, input: input)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return updated
    }

    public func deleteModification(
        id: Int64,
        referenceDate: String = todayIsoDate()
    ) throws {
        try database.deleteModification(id: id)
        try refreshSelectedVehicleData(referenceDate: referenceDate)
    }

    // MARK: - LubeLogger CSV Import & JSON Restore

    @discardableResult
    public func importLubeLoggerCsv(
        vehicleId: Int64,
        csvData: Data,
        kindOverride: ImportKind? = nil,
        referenceDate: String = todayIsoDate()
    ) throws -> ImportSummary {
        let summary = try database.importLubeloggerCsv(
            vehicleId: vehicleId,
            csvData: csvData,
            kindOverride: kindOverride
        )
        lastImportSummary = summary
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return summary
    }

    @discardableResult
    public func importLubeLoggerCsvFile(
        vehicleId: Int64,
        path: String,
        kindOverride: ImportKind? = nil,
        referenceDate: String = todayIsoDate()
    ) throws -> ImportSummary {
        let summary = try database.importLubeloggerCsvFile(
            vehicleId: vehicleId,
            path: path,
            kindOverride: kindOverride
        )
        lastImportSummary = summary
        try refreshSelectedVehicleData(referenceDate: referenceDate)
        return summary
    }

    @discardableResult
    public func importVehicleJson(
        _ jsonData: String,
        referenceDate: String = todayIsoDate()
    ) throws -> JsonImportSummary {
        let summary = try database.importVehicleJson(jsonData: jsonData)
        selectedVehicleId = summary.vehicleId
        try refreshAll(referenceDate: referenceDate)
        return summary
    }

    // MARK: - Build & Service Sheet Export & Portability

    public func exportVehicleMarkdown(vehicleId: Int64) throws -> String {
        try database.exportVehicleMarkdown(vehicleId: vehicleId)
    }

    public func exportVehicleJson(vehicleId: Int64) throws -> String {
        try database.exportVehicleJson(vehicleId: vehicleId)
    }

    public func exportVehiclePdf(vehicleId: Int64) throws -> Data {
        try database.exportVehiclePdf(vehicleId: vehicleId)
    }

    public func exportVehicleUnifiedCsv(vehicleId: Int64) throws -> String {
        try database.exportVehicleUnifiedCsv(vehicleId: vehicleId)
    }

    public func exportLubeLoggerCsvs(vehicleId: Int64) throws -> LubeLoggerCsvExports {
        try database.exportLubeloggerCsvs(vehicleId: vehicleId)
    }

    // MARK: - Error Formatting

    public func describeError(_ error: Error) -> String {
        Self.describeError(error)
    }

    public static func describeError(_ error: Error) -> String {
        guard let ffiError = error as? FfiError else {
            return error.localizedDescription
        }

        switch ffiError {
        case let .Database(message):
            return "Database error: \(message)"
        case let .Io(message):
            return "File error: \(message)"
        case let .Csv(message):
            return "CSV format error: \(message)"
        case let .Json(message):
            return "JSON export error: \(message)"
        case let .CsvImport(row, message):
            return "CSV import failed at row \(row): \(message)"
        case let .InvalidDate(value):
            return "Invalid date '\(value)'. Expected YYYY-MM-DD format."
        case let .NegativeValue(field, value):
            return "Negative value (\(value)) is not allowed for \(field)."
        case let .Validation(field, message):
            return "Invalid \(field): \(message)"
        case let .NotFound(entity, id):
            return "\(entity) #\(id) was not found."
        case let .UnsupportedSchemaVersion(version, maxSupported):
            return "Database schema v\(version) is newer than supported v\(maxSupported)."
        case let .LockPoisoned(message):
            return "Database lock error: \(message)"
        }
    }
}
