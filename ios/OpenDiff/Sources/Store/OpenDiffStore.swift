import CoreFoundation
import Foundation
import OpenDiffKit

private enum DarwinDatabaseNotificationBridge {
    static let darwinName = "com.opendiff.databaseDidChange" as CFString
    static let internalNotification = Notification.Name("com.opendiff.internal.databaseDidChange")
    private static let observerToken = DarwinObserverToken()

    private final class DarwinObserverToken: @unchecked Sendable {
        init() {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            CFNotificationCenterAddObserver(
                center,
                Unmanaged.passUnretained(self).toOpaque(),
                { _, _, _, _, _ in
                    DispatchQueue.main.async {
                        NotificationCenter.default.post(
                            name: DarwinDatabaseNotificationBridge.internalNotification,
                            object: nil
                        )
                    }
                },
                DarwinDatabaseNotificationBridge.darwinName,
                nil,
                .deliverImmediately
            )
        }
    }

    static func ensureRegistered() {
        _ = observerToken
    }

    static func post() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(darwinName), nil, nil, true)
    }
}

struct BaselineMaintenanceDraft: Identifiable, Hashable {
    let id: String
    var title: String
    var description: String
    var isEnabled: Bool
    var intervalMiles: Int64?
    var intervalDays: Int64?
    var lastCompletedOdometer: Int64?
    var lastCompletedDate: String
    var notificationsEnabled: Bool
    var countdownDisplay: CountdownDisplay = .both

    static func defaults(anchorDate: String = todayIsoDate()) -> [BaselineMaintenanceDraft] {
        [
            BaselineMaintenanceDraft(
                id: "engine-oil",
                title: "Engine Oil & Filter",
                description: "Engine oil and filter replacement",
                isEnabled: true,
                intervalMiles: 5_000,
                intervalDays: 180,
                lastCompletedOdometer: nil,
                lastCompletedDate: anchorDate,
                notificationsEnabled: true
            ),
            BaselineMaintenanceDraft(
                id: "tire-rotation",
                title: "Tire Rotation",
                description: "Rotate tires and inspect tread depth",
                isEnabled: true,
                intervalMiles: 6_000,
                intervalDays: 180,
                lastCompletedOdometer: nil,
                lastCompletedDate: anchorDate,
                notificationsEnabled: true
            ),
            BaselineMaintenanceDraft(
                id: "brake-fluid",
                title: "Brake Fluid",
                description: "Hydraulic brake fluid flush",
                isEnabled: true,
                intervalMiles: 30_000,
                intervalDays: 730,
                lastCompletedOdometer: nil,
                lastCompletedDate: anchorDate,
                notificationsEnabled: true
            ),
            BaselineMaintenanceDraft(
                id: "gear-diff-oil",
                title: "Gear / Differential Oil",
                description: "Differential and gear oil inspection/service",
                isEnabled: false,
                intervalMiles: 30_000,
                intervalDays: 1_095,
                lastCompletedOdometer: nil,
                lastCompletedDate: anchorDate,
                notificationsEnabled: false
            ),
        ]
    }
}

@MainActor
final class OpenDiffStore: ObservableObject {
    static let databaseDidChangeNotification = DarwinDatabaseNotificationBridge.internalNotification

    @Published private(set) var vehicles: [Vehicle] = []
    @Published private(set) var selectedVehicleId: Int64?
    @Published private(set) var currentOdometer: Int64?
    @Published private(set) var serviceRecords: [ServiceRecord] = []
    @Published private(set) var odometerEntries: [OdometerEntry] = []
    @Published private(set) var fuelEntries: [FuelEntry] = []
    @Published private(set) var maintenanceEvaluations: [MaintenanceEvaluation] = []
    @Published private(set) var fuelEconomyStats: FuelEconomyStats?
    @Published private(set) var modifications: [Modification] = []
    @Published private(set) var buildCostSummary: BuildCostSummary?
    @Published private(set) var lastImportSummary: ImportSummary?
    @Published private(set) var lastImportSummaryTitle: String?
    @Published private(set) var lastJsonImportSummary: JsonImportSummary?
    @Published private(set) var preparedVehicleState: PreparedVehicleState?
    @Published private(set) var preparedGarageVehicles: [PreparedGarageVehicleRow] = []
    @Published private(set) var databaseURL: URL?
    @Published private(set) var storageLocation: DatabaseStorageLocation?
    @Published private(set) var pragmaStatus: PragmaStatus?
    @Published private(set) var isBootstrapping = false
    @Published private(set) var hasCompletedBootstrap = false
    @Published var errorMessage: String?

    private static let selectedVehicleIdDefaultsKey = "opendiff.selectedVehicleId"

    private var worker: OpenDiffBackgroundWorker?
    private let isHeadless: Bool
    private var isReloadingExternalChange = false
    private var pendingExternalReload = false

    var selectedVehicle: Vehicle? {
        vehicles.first { $0.id == selectedVehicleId }
    }

    init(client: OpenDiffClient? = nil, isHeadless: Bool = false) {
        self.isHeadless = isHeadless
        if !isHeadless {
            DarwinDatabaseNotificationBridge.ensureRegistered()
        }
        if let client {
            let pragmaStatus = client.pragmaStatus
            let lastImportSummary = client.lastImportSummary
            let bootstrapSnapshot = client.bootstrapSnapshot
            let activeSnapshot = client.activeVehicleSnapshot
            let allVehicles = client.vehicles
            let odometerTexts = client.allVehicleOdometerTexts()
            let preparedActive = activeSnapshot.map { PreparedVehicleState(snapshot: $0) }
            let preparedGarage = PreparedGarageVehicleRow.buildList(
                from: allVehicles,
                activeSnapshot: activeSnapshot,
                odometerTextsByVehicleId: odometerTexts
            )

            self.hasCompletedBootstrap = true
            self.pragmaStatus = pragmaStatus
            self.lastImportSummary = lastImportSummary
            self.lastImportSummaryTitle = lastImportSummary.map {
                "Last CSV Import: \(Formatting.importKindTitle($0.kind))"
            }
            apply(
                bootstrapSnapshot,
                preparedVehicleState: preparedActive,
                preparedGarageVehicles: preparedGarage
            )
            self.worker = OpenDiffBackgroundWorker(client: client)
        }
    }

    func bootstrap() async {
        guard worker == nil, !isBootstrapping else { return }
        isBootstrapping = true
        defer {
            isBootstrapping = false
            hasCompletedBootstrap = true
        }

        do {
            try await loadDatabase()
        } catch {
            presentError(error)
        }
    }

    func reloadFromExternalChange() async {
        guard hasCompletedBootstrap, let worker else { return }
        if isReloadingExternalChange {
            pendingExternalReload = true
            return
        }
        isReloadingExternalChange = true
        defer { isReloadingExternalChange = false }

        repeat {
            pendingExternalReload = false
            do {
                let result = try await worker.refreshAll(includeEvaluations: !isHeadless)
                apply(result)
                scheduleNotificationSync(
                    previousEvaluations: result.previousEvaluations,
                    currentEvaluations: result.currentEvaluations,
                    lowPriority: true
                )
            } catch {
                presentError(error)
            }
        } while pendingExternalReload
    }

    func syncNotificationsAfterPermissionChange() async {
        guard !isHeadless, let worker else { return }
        let evaluations = await worker.allVehicleMaintenanceEvaluations()
        await MaintenanceNotificationScheduler.shared.syncScheduledReminders(
            for: vehicles,
            evaluationsByVehicle: evaluations
        )
    }

    private func loadDatabase() async throws {
        let location = try await Task.detached(priority: .userInitiated) {
            try DatabaseBootstrap.resolveDatabaseLocation()
        }.value

        let dbPath = location.url.withUnsafeFileSystemRepresentation { cString in
            cString.map { String(cString: $0) }
        } ?? location.url.path

        let savedVehicleId = isHeadless ? nil : persistedSelectedVehicleId()
        let (openedWorker, payload) = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: !isHeadless,
            preferredVehicleId: savedVehicleId
        )

        self.worker = openedWorker
        self.databaseURL = location.url
        self.storageLocation = location.storageLocation
        apply(payload)
        scheduleNotificationSync(
            currentEvaluations: payload.evaluationsByVehicle,
            lowPriority: true
        )
    }

    func selectVehicle(_ vehicleId: Int64?) async {
        do {
            let result = try await requireWorker().selectVehiclePrepared(vehicleId)
            apply(result)
        } catch {
            presentError(error)
        }
    }

    func refreshAll() async throws {
        let result = try await requireWorker().refreshAll(includeEvaluations: !isHeadless)
        apply(result)
    }

    func refreshSelectedVehicleData() async throws {
        let result = try await requireWorker().refreshSelectedVehiclePrepared()
        apply(result)
    }

    // MARK: - Vehicle CRUD

    @discardableResult
    func createVehicle(_ input: NewVehicle, initialOdometer: Int64? = nil) async throws -> Vehicle {
        let result = try await requireWorker().createVehicle(
            input,
            initialOdometer: initialOdometer,
            includeEvaluations: !isHeadless
        )
        apply(result)
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func createVehicleWithOnboardingSetup(
        _ input: NewVehicle,
        initialOdometer: Int64?,
        anchorDate: String = todayIsoDate(),
        baselineDrafts: [BaselineMaintenanceDraft]
    ) async throws -> Vehicle {
        let seeds = baselineDrafts
            .filter { $0.isEnabled }
            .map { draft in
                OnboardingBaselineRuleSeed(
                    title: draft.title,
                    description: draft.description,
                    intervalMiles: draft.intervalMiles,
                    intervalDays: draft.intervalDays,
                    lastCompletedOdometer: draft.lastCompletedOdometer,
                    lastCompletedDate: draft.lastCompletedDate,
                    notificationsEnabled: draft.notificationsEnabled,
                    countdownDisplay: draft.countdownDisplay
                )
            }

        let result = try await requireWorker().createVehicleWithOnboardingSetup(
            input,
            initialOdometer: initialOdometer,
            anchorDate: anchorDate,
            baselineRules: seeds,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateVehicle(id: Int64, input: UpdateVehicle) async throws -> Vehicle {
        let result = try await requireWorker().updateVehicle(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteVehicle(id: Int64) async {
        do {
            let result = try await requireWorker().deleteVehicle(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            if !isHeadless {
                await MaintenanceNotificationScheduler.shared.cancelReminders(forVehicleId: id)
            }
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Maintenance Rules

    @discardableResult
    func createMaintenanceRule(_ input: NewMaintenanceRule) async throws -> MaintenanceRule {
        let result = try await requireWorker().createMaintenanceRule(
            input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateMaintenanceRule(id: Int64, input: UpdateMaintenanceRule) async throws -> MaintenanceRule {
        let result = try await requireWorker().updateMaintenanceRule(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        if !isHeadless && !result.value.notificationsEnabled {
            await MaintenanceNotificationScheduler.shared.cancelReminders(
                forRuleId: id,
                vehicleId: result.value.vehicleId
            )
        }
        scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func completeMaintenanceRule(
        _ rule: MaintenanceRule,
        date: String,
        odometer: Int64,
        costCents: Int64,
        notes: String?
    ) async throws -> ServiceRecord {
        let result = try await requireWorker().completeMaintenanceRule(
            rule,
            date: date,
            odometer: odometer,
            costCents: costCents,
            notes: notes,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteMaintenanceRule(id: Int64) async {
        do {
            let result = try await requireWorker().deleteMaintenanceRule(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            if !isHeadless {
                await MaintenanceNotificationScheduler.shared.cancelReminders(forRuleId: id)
            }
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Fuel Entries

    @discardableResult
    func createFuelEntry(_ input: NewFuelEntry) async throws -> FuelEntry {
        let result = try await requireWorker().createFuelEntry(
            input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateFuelEntry(id: Int64, input: UpdateFuelEntry) async throws -> FuelEntry {
        let result = try await requireWorker().updateFuelEntry(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteFuelEntry(id: Int64) async {
        do {
            let result = try await requireWorker().deleteFuelEntry(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Service Records

    @discardableResult
    func createServiceRecord(_ input: NewServiceRecord) async throws -> ServiceRecord {
        let result = try await requireWorker().createServiceRecord(
            input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateServiceRecord(id: Int64, input: UpdateServiceRecord) async throws -> ServiceRecord {
        let result = try await requireWorker().updateServiceRecord(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteServiceRecord(id: Int64) async {
        do {
            let result = try await requireWorker().deleteServiceRecord(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Odometer Entries

    @discardableResult
    func createOdometerEntry(_ input: NewOdometerEntry) async throws -> OdometerEntry {
        let result = try await requireWorker().createOdometerEntry(
            input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateOdometerEntry(id: Int64, input: UpdateOdometerEntry) async throws -> OdometerEntry {
        let result = try await requireWorker().updateOdometerEntry(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteOdometerEntry(id: Int64) async {
        do {
            let result = try await requireWorker().deleteOdometerEntry(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - Modifications & Build Log

    @discardableResult
    func createModification(_ input: NewModification) async throws -> Modification {
        let result = try await requireWorker().createModification(
            input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func createModificationWithRule(
        _ input: NewModification,
        linkedRule: NewLinkedMaintenanceRule?
    ) async throws -> LinkedModificationResult {
        let result = try await requireWorker().createModificationWithRule(
            input,
            linkedRule: linkedRule,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func updateModification(id: Int64, input: UpdateModification) async throws -> Modification {
        let result = try await requireWorker().updateModification(
            id: id,
            input: input,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    func deleteModification(id: Int64) async {
        do {
            let result = try await requireWorker().deleteModification(
                id: id,
                includeEvaluations: !isHeadless
            )
            apply(result)
            scheduleNotificationSync(currentEvaluations: result.currentEvaluations)
            postHeadlessMutationIfNeeded()
        } catch {
            presentError(error)
        }
    }

    // MARK: - LubeLogger CSV Import & JSON Restore

    @discardableResult
    func importLubeLoggerCsvFile(
        vehicleId: Int64,
        fileURL: URL,
        kindOverride: ImportKind?
    ) async throws -> ImportSummary {
        let currentWorker = try requireWorker()
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let filePath = fileURL.withUnsafeFileSystemRepresentation { cString in
            cString.map { String(cString: $0) }
        } ?? fileURL.path

        let result = try await currentWorker.importLubeLoggerCsvFile(
            vehicleId: vehicleId,
            path: filePath,
            kindOverride: kindOverride,
            includeEvaluations: !isHeadless
        )
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    @discardableResult
    func importVehicleJson(fileURL: URL) async throws -> JsonImportSummary {
        let currentWorker = try requireWorker()
        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: fileURL)
        guard let jsonString = String(data: data, encoding: .utf8) else {
            throw FfiError.Json(message: "Backup file is not valid UTF-8 text.")
        }

        let result = try await currentWorker.importVehicleJson(
            jsonString,
            includeEvaluations: !isHeadless
        )
        lastJsonImportSummary = result.value
        apply(result)
        scheduleNotificationSync(
            previousEvaluations: result.previousEvaluations,
            currentEvaluations: result.currentEvaluations
        )
        postHeadlessMutationIfNeeded()
        return result.value
    }

    // MARK: - Build & Service Sheet Export & Portability

    func exportVehicleMarkdown(vehicleId: Int64) async throws -> String {
        try await requireWorker().exportVehicleMarkdown(vehicleId: vehicleId)
    }

    func exportVehicleJson(vehicleId: Int64) async throws -> String {
        try await requireWorker().exportVehicleJson(vehicleId: vehicleId)
    }

    func exportVehiclePdf(vehicleId: Int64) async throws -> Data {
        try await requireWorker().exportVehiclePdf(vehicleId: vehicleId)
    }

    func exportVehicleUnifiedCsv(vehicleId: Int64) async throws -> String {
        try await requireWorker().exportVehicleUnifiedCsv(vehicleId: vehicleId)
    }

    func exportLubeLoggerCsvs(vehicleId: Int64) async throws -> LubeLoggerCsvExports {
        try await requireWorker().exportLubeLoggerCsvs(vehicleId: vehicleId)
    }

    // MARK: - O(1) Raw Record Lookup Helpers

    func maintenanceEvaluation(id: Int64) -> MaintenanceEvaluation? {
        preparedVehicleState?.evaluationsByRuleId[id]
            ?? maintenanceEvaluations.first { $0.rule.id == id }
    }

    func serviceRecord(id: Int64) -> ServiceRecord? {
        preparedVehicleState?.serviceRecordsById[id]
            ?? serviceRecords.first { $0.id == id }
    }

    func odometerEntry(id: Int64) -> OdometerEntry? {
        preparedVehicleState?.odometerEntriesById[id]
            ?? odometerEntries.first { $0.id == id }
    }

    func fuelEntry(id: Int64) -> FuelEntry? {
        preparedVehicleState?.fuelEntriesById[id]
            ?? fuelEntries.first { $0.id == id }
    }

    func modification(id: Int64) -> Modification? {
        preparedVehicleState?.modificationsById[id]
            ?? modifications.first { $0.id == id }
    }

    func vehicle(id: Int64) -> Vehicle? {
        vehicles.first { $0.id == id }
    }

    // MARK: - Error Handling

    func dismissError() {
        errorMessage = nil
    }

    func presentError(_ error: Error) {
        errorMessage = describeError(error)
    }

    func describeError(_ error: Error) -> String {
        OpenDiffClient.describeError(error)
    }

    private func requireWorker() throws -> OpenDiffBackgroundWorker {
        guard let worker else {
            throw FfiError.Database(message: "Database has not been initialized yet.")
        }
        return worker
    }

    private func scheduleNotificationSync(
        previousEvaluations: [Int64: [MaintenanceEvaluation]]? = nil,
        currentEvaluations: [Int64: [MaintenanceEvaluation]],
        lowPriority: Bool = false
    ) {
        guard !isHeadless else { return }
        let vehiclesSnapshot = vehicles

        Task(priority: lowPriority ? .utility : nil) { @MainActor in
            if lowPriority {
                await Task.yield()
            }
            if let previousEvaluations {
                await MaintenanceNotificationScheduler.shared.evaluateAndNotifyOdometerTransitions(
                    before: previousEvaluations,
                    after: currentEvaluations,
                    vehicles: vehiclesSnapshot
                )
            }
            await MaintenanceNotificationScheduler.shared.syncScheduledReminders(
                for: vehiclesSnapshot,
                evaluationsByVehicle: currentEvaluations
            )
        }
    }

    private func apply(_ payload: OpenDiffBootstrapPayload) {
        pragmaStatus = payload.pragmaStatus
        lastImportSummary = payload.lastImportSummary
        lastImportSummaryTitle = payload.lastImportSummary.map {
            "Last CSV Import: \(Formatting.importKindTitle($0.kind))"
        }
        apply(
            payload.snapshot,
            preparedVehicleState: payload.preparedVehicleState,
            preparedGarageVehicles: payload.preparedGarageVehicles
        )
    }

    private func apply(_ result: WorkerSnapshotResult) {
        pragmaStatus = result.pragmaStatus
        lastImportSummary = result.lastImportSummary
        lastImportSummaryTitle = result.lastImportSummary.map {
            "Last CSV Import: \(Formatting.importKindTitle($0.kind))"
        }
        apply(
            result.snapshot,
            preparedVehicleState: result.preparedVehicleState,
            preparedGarageVehicles: result.preparedGarageVehicles
        )
    }

    private func apply<Value>(_ result: WorkerMutationResult<Value>) {
        pragmaStatus = result.pragmaStatus
        lastImportSummary = result.lastImportSummary
        lastImportSummaryTitle = result.lastImportSummary.map {
            "Last CSV Import: \(Formatting.importKindTitle($0.kind))"
        }
        apply(
            result.snapshot,
            preparedVehicleState: result.preparedVehicleState,
            preparedGarageVehicles: result.preparedGarageVehicles
        )
    }

    private func apply(
        _ snapshot: AppBootstrapSnapshot,
        preparedVehicleState precomputedState: PreparedVehicleState? = nil,
        preparedGarageVehicles precomputedGarage: [PreparedGarageVehicleRow]? = nil
    ) {
        vehicles = snapshot.vehicles
        if let active = snapshot.activeSnapshot {
            let resolvedPrepared = precomputedState ?? PreparedVehicleState(snapshot: active)
            selectedVehicleId = active.vehicle.id
            currentOdometer = active.currentOdometer
            serviceRecords = active.serviceRecords
            odometerEntries = active.odometerEntries
            fuelEntries = active.fuelEntries
            maintenanceEvaluations = active.maintenanceStatuses
            fuelEconomyStats = active.fuelStats
            modifications = active.modifications
            buildCostSummary = active.buildCostSummary
            preparedVehicleState = resolvedPrepared
            preparedGarageVehicles = precomputedGarage ?? PreparedGarageVehicleRow.buildList(
                from: snapshot.vehicles,
                activeSnapshot: active,
                currentOdometerText: resolvedPrepared.currentOdometerText
            )
        } else {
            selectedVehicleId = nil
            currentOdometer = nil
            serviceRecords = []
            odometerEntries = []
            fuelEntries = []
            maintenanceEvaluations = []
            fuelEconomyStats = nil
            modifications = []
            buildCostSummary = nil
            preparedVehicleState = nil
            preparedGarageVehicles = precomputedGarage ?? PreparedGarageVehicleRow.buildList(
                from: snapshot.vehicles,
                activeSnapshot: nil,
                currentOdometerText: nil
            )
        }
        persistSelectedVehicleId(selectedVehicleId)
    }

    private func persistedSelectedVehicleId(userDefaults: UserDefaults = .standard) -> Int64? {
        (userDefaults.object(forKey: Self.selectedVehicleIdDefaultsKey) as? NSNumber)?.int64Value
    }

    private func persistSelectedVehicleId(_ vehicleId: Int64?, userDefaults: UserDefaults = .standard) {
        guard !isHeadless else { return }
        if let vehicleId {
            userDefaults.set(NSNumber(value: vehicleId), forKey: Self.selectedVehicleIdDefaultsKey)
        } else {
            userDefaults.removeObject(forKey: Self.selectedVehicleIdDefaultsKey)
        }
    }

    private func postHeadlessMutationIfNeeded() {
        guard isHeadless else { return }
        DarwinDatabaseNotificationBridge.post()
    }
}
