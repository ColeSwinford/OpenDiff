import Foundation

public struct OnboardingBaselineRuleSeed: Sendable, Hashable {
    public let title: String
    public let description: String
    public let intervalMiles: Int64?
    public let intervalDays: Int64?
    public let lastCompletedOdometer: Int64?
    public let lastCompletedDate: String
    public let notificationsEnabled: Bool
    public let countdownDisplay: CountdownDisplay

    public init(
        title: String,
        description: String,
        intervalMiles: Int64?,
        intervalDays: Int64?,
        lastCompletedOdometer: Int64?,
        lastCompletedDate: String,
        notificationsEnabled: Bool,
        countdownDisplay: CountdownDisplay = .both
    ) {
        self.title = title
        self.description = description
        self.intervalMiles = intervalMiles
        self.intervalDays = intervalDays
        self.lastCompletedOdometer = lastCompletedOdometer
        self.lastCompletedDate = lastCompletedDate
        self.notificationsEnabled = notificationsEnabled
        self.countdownDisplay = countdownDisplay
    }
}

public struct OpenDiffBootstrapPayload: Sendable, Equatable {
    public let snapshot: AppBootstrapSnapshot
    public let preparedVehicleState: PreparedVehicleState?
    public let preparedGarageVehicles: [PreparedGarageVehicleRow]
    public let pragmaStatus: PragmaStatus?
    public let evaluationsByVehicle: [Int64: [MaintenanceEvaluation]]
    public let lastImportSummary: ImportSummary?

    public init(
        snapshot: AppBootstrapSnapshot,
        preparedVehicleState: PreparedVehicleState? = nil,
        preparedGarageVehicles: [PreparedGarageVehicleRow] = [],
        pragmaStatus: PragmaStatus?,
        evaluationsByVehicle: [Int64: [MaintenanceEvaluation]],
        lastImportSummary: ImportSummary?
    ) {
        self.snapshot = snapshot
        self.preparedVehicleState = preparedVehicleState
        self.preparedGarageVehicles = preparedGarageVehicles
        self.pragmaStatus = pragmaStatus
        self.evaluationsByVehicle = evaluationsByVehicle
        self.lastImportSummary = lastImportSummary
    }
}

public struct WorkerSnapshotResult: Sendable, Equatable {
    public let snapshot: AppBootstrapSnapshot
    public let preparedVehicleState: PreparedVehicleState?
    public let preparedGarageVehicles: [PreparedGarageVehicleRow]
    public let pragmaStatus: PragmaStatus?
    public let previousEvaluations: [Int64: [MaintenanceEvaluation]]
    public let currentEvaluations: [Int64: [MaintenanceEvaluation]]
    public let lastImportSummary: ImportSummary?

    public init(
        snapshot: AppBootstrapSnapshot,
        preparedVehicleState: PreparedVehicleState? = nil,
        preparedGarageVehicles: [PreparedGarageVehicleRow] = [],
        pragmaStatus: PragmaStatus?,
        previousEvaluations: [Int64: [MaintenanceEvaluation]],
        currentEvaluations: [Int64: [MaintenanceEvaluation]],
        lastImportSummary: ImportSummary?
    ) {
        self.snapshot = snapshot
        self.preparedVehicleState = preparedVehicleState
        self.preparedGarageVehicles = preparedGarageVehicles
        self.pragmaStatus = pragmaStatus
        self.previousEvaluations = previousEvaluations
        self.currentEvaluations = currentEvaluations
        self.lastImportSummary = lastImportSummary
    }
}

public struct WorkerMutationResult<Value: Sendable & Equatable>: Sendable, Equatable {
    public let value: Value
    public let snapshot: AppBootstrapSnapshot
    public let preparedVehicleState: PreparedVehicleState?
    public let preparedGarageVehicles: [PreparedGarageVehicleRow]
    public let pragmaStatus: PragmaStatus?
    public let previousEvaluations: [Int64: [MaintenanceEvaluation]]
    public let currentEvaluations: [Int64: [MaintenanceEvaluation]]
    public let lastImportSummary: ImportSummary?

    public init(
        value: Value,
        snapshot: AppBootstrapSnapshot,
        preparedVehicleState: PreparedVehicleState? = nil,
        preparedGarageVehicles: [PreparedGarageVehicleRow] = [],
        pragmaStatus: PragmaStatus?,
        previousEvaluations: [Int64: [MaintenanceEvaluation]],
        currentEvaluations: [Int64: [MaintenanceEvaluation]],
        lastImportSummary: ImportSummary?
    ) {
        self.value = value
        self.snapshot = snapshot
        self.preparedVehicleState = preparedVehicleState
        self.preparedGarageVehicles = preparedGarageVehicles
        self.pragmaStatus = pragmaStatus
        self.previousEvaluations = previousEvaluations
        self.currentEvaluations = currentEvaluations
        self.lastImportSummary = lastImportSummary
    }
}

/// Serializes all SQLite/UniFFI calls off `@MainActor` on a dedicated Swift `actor`.
public actor OpenDiffBackgroundWorker {
    private let client: OpenDiffClient

    public init(client: OpenDiffClient) {
        self.client = client
    }

    public static func open(
        path: String,
        preferredVehicleId: Int64? = nil,
        referenceDate: String = Formatting.todayIsoDateString()
    ) async throws -> OpenDiffBackgroundWorker {
        let client = try OpenDiffClient(
            path: path,
            preferredVehicleId: preferredVehicleId,
            referenceDate: referenceDate
        )
        return OpenDiffBackgroundWorker(client: client)
    }

    public static func openBootstrap(
        path: String,
        includeEvaluations: Bool = true,
        preferredVehicleId: Int64? = nil,
        referenceDate: String = Formatting.todayIsoDateString()
    ) async throws -> (worker: OpenDiffBackgroundWorker, payload: OpenDiffBootstrapPayload) {
        let client = try OpenDiffClient(
            path: path,
            preferredVehicleId: preferredVehicleId,
            referenceDate: referenceDate
        )
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let payload = makeBootstrapPayload(
            for: client,
            evaluationsByVehicle: evaluations,
            referenceDate: referenceDate
        )
        let worker = OpenDiffBackgroundWorker(client: client)
        return (worker, payload)
    }

    private nonisolated static func preparePresentationState(
        for snapshot: AppBootstrapSnapshot,
        odometerTextsByVehicleId: [Int64: String] = [:],
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> (vehicleState: PreparedVehicleState?, garageVehicles: [PreparedGarageVehicleRow]) {
        let vehicleState = snapshot.activeSnapshot.map {
            PreparedVehicleState(snapshot: $0, referenceDate: referenceDate)
        }
        var resolvedOdometers = odometerTextsByVehicleId
        if let activeId = snapshot.activeSnapshot?.vehicle.id,
           let activeOdomText = vehicleState?.currentOdometerText {
            resolvedOdometers[activeId] = activeOdomText
        }
        let garageVehicles = PreparedGarageVehicleRow.buildList(
            from: snapshot.vehicles,
            activeSnapshot: snapshot.activeSnapshot,
            odometerTextsByVehicleId: resolvedOdometers
        )
        return (vehicleState, garageVehicles)
    }

    private nonisolated static func makeBootstrapPayload(
        for client: OpenDiffClient,
        evaluationsByVehicle: [Int64: [MaintenanceEvaluation]],
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> OpenDiffBootstrapPayload {
        let snapshot = client.bootstrapSnapshot
        let prepared = preparePresentationState(
            for: snapshot,
            odometerTextsByVehicleId: client.allVehicleOdometerTexts(),
            referenceDate: referenceDate
        )
        return OpenDiffBootstrapPayload(
            snapshot: snapshot,
            preparedVehicleState: prepared.vehicleState,
            preparedGarageVehicles: prepared.garageVehicles,
            pragmaStatus: client.pragmaStatus,
            evaluationsByVehicle: evaluationsByVehicle,
            lastImportSummary: client.lastImportSummary
        )
    }

    private func makeBootstrapPayload(
        evaluationsByVehicle: [Int64: [MaintenanceEvaluation]],
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> OpenDiffBootstrapPayload {
        Self.makeBootstrapPayload(
            for: client,
            evaluationsByVehicle: evaluationsByVehicle,
            referenceDate: referenceDate
        )
    }

    private func makeSnapshotResult(
        previousEvaluations: [Int64: [MaintenanceEvaluation]] = [:],
        currentEvaluations: [Int64: [MaintenanceEvaluation]] = [:],
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> WorkerSnapshotResult {
        let snapshot = client.bootstrapSnapshot
        let prepared = Self.preparePresentationState(
            for: snapshot,
            odometerTextsByVehicleId: client.allVehicleOdometerTexts(),
            referenceDate: referenceDate
        )
        return WorkerSnapshotResult(
            snapshot: snapshot,
            preparedVehicleState: prepared.vehicleState,
            preparedGarageVehicles: prepared.garageVehicles,
            pragmaStatus: client.pragmaStatus,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            lastImportSummary: client.lastImportSummary
        )
    }

    private func makeMutationResult<Value: Sendable & Equatable>(
        value: Value,
        previousEvaluations: [Int64: [MaintenanceEvaluation]] = [:],
        currentEvaluations: [Int64: [MaintenanceEvaluation]] = [:],
        referenceDate: String = Formatting.todayIsoDateString()
    ) -> WorkerMutationResult<Value> {
        let snapshot = client.bootstrapSnapshot
        let prepared = Self.preparePresentationState(
            for: snapshot,
            odometerTextsByVehicleId: client.allVehicleOdometerTexts(),
            referenceDate: referenceDate
        )
        return WorkerMutationResult(
            value: value,
            snapshot: snapshot,
            preparedVehicleState: prepared.vehicleState,
            preparedGarageVehicles: prepared.garageVehicles,
            pragmaStatus: client.pragmaStatus,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            lastImportSummary: client.lastImportSummary
        )
    }

    public static func openInMemory(
        preferredVehicleId: Int64? = nil,
        referenceDate: String = Formatting.todayIsoDateString()
    ) async throws -> OpenDiffBackgroundWorker {
        let client = try OpenDiffClient.openInMemory(
            preferredVehicleId: preferredVehicleId,
            referenceDate: referenceDate
        )
        return OpenDiffBackgroundWorker(client: client)
    }

    private func cachedOrQueriedEvaluations(
        forVehicleId vehicleId: Int64,
        includeEvaluations: Bool,
        referenceDate: String
    ) -> [Int64: [MaintenanceEvaluation]] {
        guard includeEvaluations else { return [:] }
        if vehicleId == client.selectedVehicleId {
            return [vehicleId: client.maintenanceEvaluations]
        }
        if let evaluations = try? client.database.evaluateMaintenance(
            vehicleId: vehicleId,
            referenceDate: referenceDate,
            odometerOverride: nil
        ) {
            return [vehicleId: evaluations]
        }
        return [:]
    }

    // MARK: - Snapshot & Selection

    public func loadAppSnapshot(
        referenceDate: String = todayIsoDate()
    ) throws -> AppBootstrapSnapshot {
        try client.refreshAll(referenceDate: referenceDate)
        return client.bootstrapSnapshot
    }

    public func loadBootstrapPayload(
        includeEvaluations: Bool = true,
        preferredVehicleId: Int64? = nil,
        referenceDate: String = todayIsoDate()
    ) throws -> OpenDiffBootstrapPayload {
        try client.refreshAll(preferredVehicleId: preferredVehicleId, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeBootstrapPayload(evaluationsByVehicle: evaluations, referenceDate: referenceDate)
    }

    public func selectVehicle(
        _ vehicleId: Int64?,
        referenceDate: String = todayIsoDate()
    ) throws -> AppBootstrapSnapshot {
        try client.selectVehicle(vehicleId, referenceDate: referenceDate)
        return client.bootstrapSnapshot
    }

    public func selectVehiclePrepared(
        _ vehicleId: Int64?,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerSnapshotResult {
        try client.selectVehicle(vehicleId, referenceDate: referenceDate)
        return makeSnapshotResult(referenceDate: referenceDate)
    }

    public func refreshAll(
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        try client.refreshAll(referenceDate: referenceDate)
        let currentEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func refreshSelectedVehicleData(
        referenceDate: String = todayIsoDate()
    ) throws -> AppBootstrapSnapshot {
        try client.refreshSelectedVehicleData(referenceDate: referenceDate)
        return client.bootstrapSnapshot
    }

    public func refreshSelectedVehiclePrepared(
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerSnapshotResult {
        try client.refreshSelectedVehicleData(referenceDate: referenceDate)
        return makeSnapshotResult(referenceDate: referenceDate)
    }

    public func allVehicleMaintenanceEvaluations(
        referenceDate: String = todayIsoDate()
    ) -> [Int64: [MaintenanceEvaluation]] {
        client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
    }

    // MARK: - Vehicle CRUD

    public func createVehicle(
        _ input: NewVehicle,
        initialOdometer: Int64? = nil,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<Vehicle> {
        if let initialOdometer, initialOdometer < 0 {
            throw FfiError.NegativeValue(field: "odometer", value: initialOdometer)
        }
        let created = try client.createVehicle(input, referenceDate: referenceDate)
        if let initialOdometer, initialOdometer >= 0 {
            _ = try client.database.createOdometerEntry(
                input: NewOdometerEntry(
                    vehicleId: created.id,
                    date: referenceDate,
                    odometer: initialOdometer,
                    notes: "Initial odometer"
                )
            )
            try client.refreshAll(referenceDate: referenceDate)
        }
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: created,
            currentEvaluations: evaluations,
            referenceDate: referenceDate
        )
    }

    public func createVehicleWithOnboardingSetup(
        _ input: NewVehicle,
        initialOdometer: Int64?,
        anchorDate: String = Formatting.todayIsoDateString(),
        baselineRules: [OnboardingBaselineRuleSeed],
        includeEvaluations: Bool = true
    ) throws -> WorkerMutationResult<Vehicle> {
        if let initialOdometer, initialOdometer < 0 {
            throw FfiError.NegativeValue(field: "odometer", value: initialOdometer)
        }

        let created = try client.createVehicle(input, referenceDate: anchorDate)

        if let initialOdometer, initialOdometer >= 0 {
            _ = try client.database.createOdometerEntry(
                input: NewOdometerEntry(
                    vehicleId: created.id,
                    date: anchorDate,
                    odometer: initialOdometer,
                    notes: "Initial odometer"
                )
            )
        }

        for seed in baselineRules {
            let trimmedTitle = seed.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedDescription = seed.description.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedLastDate = seed.lastCompletedDate.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedLastOdometer = seed.lastCompletedOdometer ?? initialOdometer

            _ = try client.database.createMaintenanceRule(
                input: NewMaintenanceRule(
                    vehicleId: created.id,
                    name: trimmedTitle,
                    intervalOdometer: seed.intervalMiles,
                    intervalDays: seed.intervalDays,
                    lastCompletedDate: trimmedLastDate.isEmpty ? nil : trimmedLastDate,
                    lastCompletedOdometer: resolvedLastOdometer,
                    notes: trimmedDescription.isEmpty ? nil : trimmedDescription,
                    notificationsEnabled: seed.notificationsEnabled,
                    countdownDisplay: seed.countdownDisplay
                )
            )
        }

        try client.refreshAll(referenceDate: anchorDate)

        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: anchorDate)
            : [:]
        return makeMutationResult(
            value: created,
            currentEvaluations: evaluations,
            referenceDate: anchorDate
        )
    }

    public func updateVehicle(
        id: Int64,
        input: UpdateVehicle,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<Vehicle> {
        let updated = try client.updateVehicle(id: id, input: input, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: updated,
            currentEvaluations: evaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteVehicle(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteVehicle(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - Maintenance Rules

    public func createMaintenanceRule(
        _ input: NewMaintenanceRule,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<MaintenanceRule> {
        let created = try client.createMaintenanceRule(input, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: created,
            currentEvaluations: evaluations,
            referenceDate: referenceDate
        )
    }

    public func updateMaintenanceRule(
        id: Int64,
        input: UpdateMaintenanceRule,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<MaintenanceRule> {
        let updated = try client.updateMaintenanceRule(id: id, input: input, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: updated,
            currentEvaluations: evaluations,
            referenceDate: referenceDate
        )
    }

    public func completeMaintenanceRule(
        _ rule: MaintenanceRule,
        date: String,
        odometer: Int64,
        costCents: Int64,
        notes: String?,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<ServiceRecord> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: rule.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )

        let created = try client.database.createServiceRecord(
            input: NewServiceRecord(
                vehicleId: rule.vehicleId,
                date: date,
                odometer: odometer,
                description: rule.name,
                costCents: costCents,
                category: "Maintenance",
                notes: notes,
                kind: .service
            )
        )

        let advancedCalendarAnchor: String?
        if let calValue = rule.calendarIntervalValue,
           let calUnit = rule.calendarIntervalUnit,
           let calAnchor = rule.calendarAnchorDate {
            advancedCalendarAnchor = try advanceCalendarAnchorOnCompletion(
                anchorDate: calAnchor,
                value: calValue,
                unit: calUnit,
                completedDate: date
            )
        } else {
            advancedCalendarAnchor = nil
        }

        _ = try client.database.updateMaintenanceRule(
            id: rule.id,
            input: UpdateMaintenanceRule(
                name: rule.name,
                intervalOdometer: rule.intervalOdometer,
                intervalDays: rule.intervalDays,
                lastCompletedDate: date,
                lastCompletedOdometer: odometer,
                notes: rule.notes,
                notificationsEnabled: rule.notificationsEnabled,
                countdownDisplay: rule.countdownDisplay,
                calendarIntervalValue: rule.calendarIntervalValue,
                calendarIntervalUnit: rule.calendarIntervalUnit,
                calendarAnchorDate: advancedCalendarAnchor,
                reminderLeadDays: rule.reminderLeadDays
            )
        )

        try client.refreshSelectedVehicleData(referenceDate: referenceDate)

        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: rule.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: created,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteMaintenanceRule(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteMaintenanceRule(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - Fuel Entries

    public func createFuelEntry(
        _ input: NewFuelEntry,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<FuelEntry> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        let created = try client.createFuelEntry(input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: created,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func updateFuelEntry(
        id: Int64,
        input: UpdateFuelEntry,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<FuelEntry> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let updated = try client.updateFuelEntry(id: id, input: input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: updated.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: updated,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteFuelEntry(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteFuelEntry(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - Service Records

    public func createServiceRecord(
        _ input: NewServiceRecord,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<ServiceRecord> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        let created = try client.createServiceRecord(input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: created,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func updateServiceRecord(
        id: Int64,
        input: UpdateServiceRecord,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<ServiceRecord> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let updated = try client.updateServiceRecord(id: id, input: input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: updated.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: updated,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteServiceRecord(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteServiceRecord(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - Odometer Entries

    public func createOdometerEntry(
        _ input: NewOdometerEntry,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<OdometerEntry> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        let created = try client.createOdometerEntry(input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: created,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func updateOdometerEntry(
        id: Int64,
        input: UpdateOdometerEntry,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<OdometerEntry> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let updated = try client.updateOdometerEntry(id: id, input: input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: updated.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: updated,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteOdometerEntry(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteOdometerEntry(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - Modifications & Build Log

    public func createModification(
        _ input: NewModification,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<Modification> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        let created = try client.createModification(input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: created,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func createModificationWithRule(
        _ input: NewModification,
        linkedRule: NewLinkedMaintenanceRule? = nil,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<LinkedModificationResult> {
        let previousEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        let result = try client.createModificationWithRule(
            input,
            linkedRule: linkedRule,
            referenceDate: referenceDate
        )
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: input.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: result,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func updateModification(
        id: Int64,
        input: UpdateModification,
        includeEvaluations: Bool = true,
        referenceDate: String = Formatting.todayIsoDateString()
    ) throws -> WorkerMutationResult<Modification> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let updated = try client.updateModification(id: id, input: input, referenceDate: referenceDate)
        let currentEvaluations = cachedOrQueriedEvaluations(
            forVehicleId: updated.vehicleId,
            includeEvaluations: includeEvaluations,
            referenceDate: referenceDate
        )
        return makeMutationResult(
            value: updated,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func deleteModification(
        id: Int64,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerSnapshotResult {
        try client.deleteModification(id: id, referenceDate: referenceDate)
        let evaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeSnapshotResult(currentEvaluations: evaluations, referenceDate: referenceDate)
    }

    // MARK: - LubeLogger CSV Import & JSON Restore

    public func importLubeLoggerCsv(
        vehicleId: Int64,
        csvData: Data,
        kindOverride: ImportKind? = nil,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<ImportSummary> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let summary = try client.importLubeLoggerCsv(
            vehicleId: vehicleId,
            csvData: csvData,
            kindOverride: kindOverride,
            referenceDate: referenceDate
        )
        let currentEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: summary,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func importLubeLoggerCsvFile(
        vehicleId: Int64,
        path: String,
        kindOverride: ImportKind? = nil,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<ImportSummary> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let summary = try client.importLubeLoggerCsvFile(
            vehicleId: vehicleId,
            path: path,
            kindOverride: kindOverride,
            referenceDate: referenceDate
        )
        let currentEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: summary,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    public func importVehicleJson(
        _ jsonData: String,
        includeEvaluations: Bool = true,
        referenceDate: String = todayIsoDate()
    ) throws -> WorkerMutationResult<JsonImportSummary> {
        let previousEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        let summary = try client.importVehicleJson(jsonData, referenceDate: referenceDate)
        let currentEvaluations = includeEvaluations
            ? client.allVehicleMaintenanceEvaluations(referenceDate: referenceDate)
            : [:]
        return makeMutationResult(
            value: summary,
            previousEvaluations: previousEvaluations,
            currentEvaluations: currentEvaluations,
            referenceDate: referenceDate
        )
    }

    // MARK: - Build & Service Sheet Export & Portability

    public func exportVehicleMarkdown(vehicleId: Int64) throws -> String {
        try client.exportVehicleMarkdown(vehicleId: vehicleId)
    }

    public func exportVehicleJson(vehicleId: Int64) throws -> String {
        try client.exportVehicleJson(vehicleId: vehicleId)
    }

    public func exportVehiclePdf(vehicleId: Int64) throws -> Data {
        try client.exportVehiclePdf(vehicleId: vehicleId)
    }

    public func exportVehicleUnifiedCsv(vehicleId: Int64) throws -> String {
        try client.exportVehicleUnifiedCsv(vehicleId: vehicleId)
    }

    public func exportLubeLoggerCsvs(vehicleId: Int64) throws -> LubeLoggerCsvExports {
        try client.exportLubeLoggerCsvs(vehicleId: vehicleId)
    }
}
