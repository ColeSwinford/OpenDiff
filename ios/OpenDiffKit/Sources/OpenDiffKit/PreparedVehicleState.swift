import Foundation

public struct PreparedMaintenanceRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let title: String
    public let notificationsEnabled: Bool
    public let status: DueStatus
    public let statusLabel: String
    public let statusSystemImage: String
    public let primaryCountdownText: String?
    public let primaryIsOverdue: Bool
    public let secondaryCountdownText: String?
    public let secondaryIsOverdue: Bool
    public let odometerCountdownText: String?
    public let odometerIsOverdue: Bool
    public let daysCountdownText: String?
    public let daysIsOverdue: Bool
    public let combinedCountdownText: String?
    public let dueOdometerText: String?
    public let dueDateText: String?
    public let notes: String?
    public let isAwaitingOdometer: Bool

    public init(evaluation: MaintenanceEvaluation, vehicleHasOdometer: Bool = true) {
        let presentation = PreparedVehicleState.statusPresentation(for: evaluation.status)
        let countdown = Formatting.visibleCountdownMetrics(for: evaluation)

        let odomText = countdown.odometerRemaining.map(Formatting.maintenanceOdometerCountdown)
        let odomOverdue = (countdown.odometerRemaining ?? 1) <= 0
        let daysText = countdown.daysRemaining.map(Formatting.maintenanceDaysCountdown)
        let daysOverdue = (countdown.daysRemaining ?? 1) <= 0

        let primaryText: String?
        let primaryOverdue: Bool
        let secondaryText: String?
        let secondaryOverdue: Bool
        let combined: String?

        switch (odomText, daysText) {
        case let (o?, d?):
            primaryText = o
            primaryOverdue = odomOverdue
            secondaryText = d
            secondaryOverdue = daysOverdue
            combined = "\(o) · \(d)"
        case let (o?, nil):
            primaryText = o
            primaryOverdue = odomOverdue
            secondaryText = nil
            secondaryOverdue = false
            combined = o
        case let (nil, d?):
            primaryText = d
            primaryOverdue = daysOverdue
            secondaryText = nil
            secondaryOverdue = false
            combined = d
        case (nil, nil):
            primaryText = nil
            primaryOverdue = false
            secondaryText = nil
            secondaryOverdue = false
            combined = nil
        }

        self.id = evaluation.rule.id
        self.title = evaluation.rule.name
        self.notificationsEnabled = evaluation.rule.notificationsEnabled
        self.status = evaluation.status
        self.statusLabel = presentation.label
        self.statusSystemImage = presentation.systemImage
        self.primaryCountdownText = primaryText
        self.primaryIsOverdue = primaryOverdue
        self.secondaryCountdownText = secondaryText
        self.secondaryIsOverdue = secondaryOverdue
        self.odometerCountdownText = odomText
        self.odometerIsOverdue = odomOverdue
        self.daysCountdownText = daysText
        self.daysIsOverdue = daysOverdue
        self.combinedCountdownText = combined
        self.dueOdometerText = evaluation.dueOdometer.map { "Due at \(Formatting.odometer($0))" }
        self.dueDateText = evaluation.dueDate.map { "Due on \($0)" }
        self.notes = evaluation.rule.notes.flatMap { $0.isEmpty ? nil : $0 }
        let hasMileageInterval = evaluation.rule.intervalOdometer != nil
        let hasDaysInterval = evaluation.rule.intervalDays != nil
        let expectsMileageDisplay = !hasDaysInterval
            || evaluation.rule.countdownDisplay == .both
            || evaluation.rule.countdownDisplay == .miles
        self.isAwaitingOdometer = !vehicleHasOdometer
            && odomText == nil
            && hasMileageInterval
            && expectsMileageDisplay
    }
}

public struct PreparedServiceRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let kind: ServiceKind
    public let kindTitle: String
    public let kindSystemImage: String
    public let descriptionText: String
    public let costText: String
    public let dateText: String
    public let metadataDateText: String
    public let odometerText: String
    public let categoryText: String?
    public let notes: String?

    public init(record: ServiceRecord) {
        let kindTitle = Formatting.serviceKindTitle(record.kind)
        self.id = record.id
        self.kind = record.kind
        self.kindTitle = kindTitle
        self.kindSystemImage = record.kind == .repair ? "wrench.and.screwdriver" : "wrench"
        self.descriptionText = record.description
        self.costText = Formatting.cents(record.costCents)
        self.dateText = record.date
        self.metadataDateText = "\(kindTitle) · \(record.date)"
        self.odometerText = Formatting.odometer(record.odometer)
        self.categoryText = record.category.flatMap { $0.isEmpty ? nil : $0 }
        self.notes = record.notes.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct PreparedOdometerRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let odometerText: String
    public let dateText: String
    public let notes: String?

    public init(entry: OdometerEntry) {
        self.id = entry.id
        self.odometerText = Formatting.odometer(entry.odometer)
        self.dateText = entry.date
        self.notes = entry.notes.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct PreparedFuelSegmentRow: Equatable, Sendable, Identifiable {
    public let id: Int
    public let dateRangeText: String
    public let economyText: String
    public let distanceText: String
    public let volumeText: String
    public let costText: String
    public let fillCountText: String?

    public init(id: Int, segment: FuelSegment) {
        self.id = id
        self.dateRangeText = "\(segment.startDate) → \(segment.endDate)"
        self.economyText = segment.economyHundredths.map {
            "\(Formatting.economyHundredths($0)) MPG"
        } ?? "--"
        self.distanceText = Formatting.odometer(segment.distance)
        self.volumeText = "\(Formatting.milliunits(segment.fuelMilliunits)) gal"
        self.costText = Formatting.cents(segment.costCents)
        self.fillCountText = segment.fillCount > 1 ? "\(segment.fillCount) fills" : nil
    }
}

public struct PreparedFuelRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let dateText: String
    public let costText: String
    public let odometerText: String?
    public let volumeText: String
    public let unitPriceText: String?
    public let isPartial: Bool
    public let missedFillUp: Bool
    public let notes: String?

    public init(entry: FuelEntry) {
        self.id = entry.id
        self.dateText = entry.date
        self.costText = Formatting.cents(entry.costCents)
        self.odometerText = entry.odometer.map(Formatting.odometer)
        self.volumeText = "\(Formatting.milliunits(entry.fuelMilliunits)) gal"
        self.unitPriceText = Formatting.effectiveUnitPriceDisplay(
            totalCostCents: entry.costCents,
            volumeMilliunits: entry.fuelMilliunits
        )
        self.isPartial = !entry.isFullTank
        self.missedFillUp = entry.missedFillUp
        self.notes = entry.notes.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct PreparedBuildCategoryRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let category: String
    public let modCount: UInt32
    public let partCountText: String
    public let totalCostText: String

    public init(categoryCost: BuildCategoryCost) {
        self.id = categoryCost.category
        self.category = categoryCost.category
        self.modCount = categoryCost.modCount
        self.partCountText = "\(categoryCost.modCount) part\(categoryCost.modCount == 1 ? "" : "s")"
        self.totalCostText = Formatting.cents(categoryCost.totalCostCents)
    }
}

public struct PreparedModRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let partName: String
    public let brand: String?
    public let category: String
    public let installDateText: String
    public let installOdometerText: String?
    public let costText: String
    public let linkedRuleId: Int64?
    public let linkedRuleName: String?
    public let linkedStatus: DueStatus?
    public let linkedStatusLabel: String?
    public let linkedStatusSystemImage: String?
    public let notes: String?

    public init(modification: Modification, linkedEvaluation: MaintenanceEvaluation?) {
        self.id = modification.id
        self.partName = modification.partName
        self.brand = modification.brand.flatMap { $0.isEmpty ? nil : $0 }
        self.category = modification.category
        self.installDateText = modification.installDate
        self.installOdometerText = modification.installOdometer.map(Formatting.odometer)
        self.costText = Formatting.cents(modification.costCents)
        self.linkedRuleId = linkedEvaluation?.rule.id ?? modification.maintenanceRuleId
        self.linkedRuleName = linkedEvaluation?.rule.name
        self.linkedStatus = linkedEvaluation?.status
        if let status = linkedEvaluation?.status {
            let presentation = PreparedVehicleState.statusPresentation(for: status)
            self.linkedStatusLabel = presentation.label
            self.linkedStatusSystemImage = presentation.systemImage
        } else {
            self.linkedStatusLabel = nil
            self.linkedStatusSystemImage = nil
        }
        self.notes = modification.notes.flatMap { $0.isEmpty ? nil : $0 }
    }
}

public struct PreparedGarageVehicleRow: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let title: String
    public let subtitle: String
    public let accessibilitySelectLabel: String
    public let accessibilityEditLabel: String
    public let icon: String
    public let colorHex: String
    public let isSelected: Bool

    public init(vehicle: Vehicle, isSelected: Bool, currentOdometerText: String?) {
        let title = Formatting.vehicleTitle(vehicle)
        var subtitleParts: [String] = []
        if isSelected, let currentOdometerText {
            subtitleParts.append(currentOdometerText)
        }
        if let plate = vehicle.licensePlate, !plate.isEmpty {
            subtitleParts.append(plate)
        }
        let subtitle: String
        if !subtitleParts.isEmpty {
            subtitle = subtitleParts.joined(separator: " · ")
        } else if vehicle.year == nil {
            subtitle = "Equipment"
        } else {
            subtitle = isSelected ? "Active" : "Tap to select"
        }

        self.id = vehicle.id
        self.title = title
        self.subtitle = subtitle
        self.accessibilitySelectLabel = isSelected ? "\(title), Active Vehicle" : "Select \(title)"
        self.accessibilityEditLabel = "Edit \(title)"
        self.icon = vehicle.icon
        self.colorHex = vehicle.colorHex
        self.isSelected = isSelected
    }

    public static func buildList(
        from vehicles: [Vehicle],
        activeSnapshot: VehicleDashboardSnapshot?,
        currentOdometerText: String?
    ) -> [PreparedGarageVehicleRow] {
        let activeId = activeSnapshot?.vehicle.id
        return vehicles.map { vehicle in
            let isSelected = vehicle.id == activeId
            return PreparedGarageVehicleRow(
                vehicle: vehicle,
                isSelected: isSelected,
                currentOdometerText: isSelected ? currentOdometerText : nil
            )
        }
    }
}

public struct PreparedVehicleState: Equatable, Sendable {
    public let vehicleId: Int64
    public let vehicleTitle: String
    public let currentOdometerText: String?
    public let importCsvTitle: String
    public let exportSheetDescription: String

    // Maintenance
    public let hasRulesAwaitingOdometer: Bool
    public let maintenanceRows: [PreparedMaintenanceRow]
    public let dueMaintenanceRows: [PreparedMaintenanceRow]
    public let upcomingMaintenanceRows: [PreparedMaintenanceRow]

    // Logs (Service/Repair & Odometer)
    public let serviceRows: [PreparedServiceRow]
    public let serviceOnlyRows: [PreparedServiceRow]
    public let repairOnlyRows: [PreparedServiceRow]
    public let odometerRows: [PreparedOdometerRow]

    // Fuel & Economy
    public let overallEconomyText: String
    public let totalFuelText: String
    public let trackedDistanceText: String
    public let totalFuelCostText: String
    public let fuelFillCountText: String
    public let fuelSegmentRows: [PreparedFuelSegmentRow]
    public let fuelRows: [PreparedFuelRow]

    // Modifications & Build Log
    public let buildModCountText: String
    public let totalBuildCostText: String
    public let buildCategoryRows: [PreparedBuildCategoryRow]
    public let modRows: [PreparedModRow]
    public let modRowsByCategory: [String: [PreparedModRow]]

    // O(1) lookup tables by ID for opening editor/completion sheets without linear scans
    public let evaluationsByRuleId: [Int64: MaintenanceEvaluation]
    public let serviceRecordsById: [Int64: ServiceRecord]
    public let odometerEntriesById: [Int64: OdometerEntry]
    public let fuelEntriesById: [Int64: FuelEntry]
    public let modificationsById: [Int64: Modification]

    public init(snapshot: VehicleDashboardSnapshot) {
        let title = Formatting.vehicleTitle(snapshot.vehicle)
        let odomText = snapshot.currentOdometer.map(Formatting.odometer)
        self.vehicleId = snapshot.vehicle.id
        self.vehicleTitle = title
        self.currentOdometerText = odomText
        self.importCsvTitle = "Import CSV for \(title)"
        self.exportSheetDescription = "Export PDF, Markdown, JSON backup, Unified CSV, or LubeLogger CSV bundle for \(title)."

        // Index maintenance evaluations by rule ID in O(R) for O(1) lookups during mod row assembly and editor opens.
        let evaluationsMap = Dictionary(
            snapshot.maintenanceStatuses.map { ($0.rule.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        self.evaluationsByRuleId = evaluationsMap

        let hasRecordedOdometer = snapshot.currentOdometer != nil
        var allMaint: [PreparedMaintenanceRow] = []
        allMaint.reserveCapacity(snapshot.maintenanceStatuses.count)
        var overdueRows: [PreparedMaintenanceRow] = []
        var dueSoonRows: [PreparedMaintenanceRow] = []
        var upcomingRows: [PreparedMaintenanceRow] = []
        var anyAwaitingOdometer = false

        for evaluation in snapshot.maintenanceStatuses {
            let row = PreparedMaintenanceRow(
                evaluation: evaluation,
                vehicleHasOdometer: hasRecordedOdometer
            )
            if row.isAwaitingOdometer {
                anyAwaitingOdometer = true
            }
            allMaint.append(row)
            switch evaluation.status {
            case .overdue:
                overdueRows.append(row)
            case .dueSoon:
                dueSoonRows.append(row)
            case .ok, .unknown:
                upcomingRows.append(row)
            }
        }
        self.hasRulesAwaitingOdometer = anyAwaitingOdometer
        self.maintenanceRows = allMaint
        self.dueMaintenanceRows = overdueRows + dueSoonRows
        self.upcomingMaintenanceRows = upcomingRows

        // Service & Repair logs (sorted reverse-chronological once off @MainActor)
        let sortedServices = snapshot.serviceRecords.sorted {
            ($0.date, $0.id) > ($1.date, $1.id)
        }
        var servicesById: [Int64: ServiceRecord] = [:]
        servicesById.reserveCapacity(sortedServices.count)
        var allServices: [PreparedServiceRow] = []
        allServices.reserveCapacity(sortedServices.count)
        var onlyServices: [PreparedServiceRow] = []
        var onlyRepairs: [PreparedServiceRow] = []

        for record in sortedServices {
            servicesById[record.id] = record
            let row = PreparedServiceRow(record: record)
            allServices.append(row)
            switch record.kind {
            case .service:
                onlyServices.append(row)
            case .repair:
                onlyRepairs.append(row)
            }
        }
        self.serviceRecordsById = servicesById
        self.serviceRows = allServices
        self.serviceOnlyRows = onlyServices
        self.repairOnlyRows = onlyRepairs

        // Odometer entries (sorted reverse-chronological once off @MainActor)
        let sortedOdometers = snapshot.odometerEntries.sorted {
            ($0.date, $0.id) > ($1.date, $1.id)
        }
        var odometersById: [Int64: OdometerEntry] = [:]
        odometersById.reserveCapacity(sortedOdometers.count)
        var allOdometers: [PreparedOdometerRow] = []
        allOdometers.reserveCapacity(sortedOdometers.count)
        for entry in sortedOdometers {
            odometersById[entry.id] = entry
            allOdometers.append(PreparedOdometerRow(entry: entry))
        }
        self.odometerEntriesById = odometersById
        self.odometerRows = allOdometers

        // Fuel summary, reversed segments, and fuel entries (including one-shot unit price computation)
        let stats = snapshot.fuelStats
        self.overallEconomyText = stats.overallEconomyHundredths.map {
            "\(Formatting.economyHundredths($0)) MPG"
        } ?? "--"
        self.totalFuelText = "\(Formatting.milliunits(stats.totalFuelMilliunits)) gal"
        self.trackedDistanceText = Formatting.odometer(stats.trackedDistance)
        self.totalFuelCostText = Formatting.cents(stats.totalCostCents)
        self.fuelFillCountText = "\(stats.entryCount)"

        var preparedSegments: [PreparedFuelSegmentRow] = []
        preparedSegments.reserveCapacity(stats.segments.count)
        for (offset, segment) in stats.segments.reversed().enumerated() {
            preparedSegments.append(PreparedFuelSegmentRow(id: offset, segment: segment))
        }
        self.fuelSegmentRows = preparedSegments

        let sortedFuel = snapshot.fuelEntries.sorted {
            ($0.date, $0.id) > ($1.date, $1.id)
        }
        var fuelMap: [Int64: FuelEntry] = [:]
        fuelMap.reserveCapacity(sortedFuel.count)
        var preparedFuel: [PreparedFuelRow] = []
        preparedFuel.reserveCapacity(sortedFuel.count)
        for entry in sortedFuel {
            fuelMap[entry.id] = entry
            preparedFuel.append(PreparedFuelRow(entry: entry))
        }
        self.fuelEntriesById = fuelMap
        self.fuelRows = preparedFuel

        // Modifications, category rollups, and O(1) linked rule resolution
        let summary = snapshot.buildCostSummary
        self.buildModCountText = "\(summary.modCount)"
        self.totalBuildCostText = Formatting.cents(summary.totalCostCents)
        self.buildCategoryRows = summary.byCategory.map(PreparedBuildCategoryRow.init(categoryCost:))

        let sortedMods = snapshot.modifications.sorted {
            ($0.installDate, $0.id) > ($1.installDate, $1.id)
        }
        var modsMap: [Int64: Modification] = [:]
        modsMap.reserveCapacity(sortedMods.count)
        var preparedMods: [PreparedModRow] = []
        preparedMods.reserveCapacity(sortedMods.count)
        var groupedMods: [String: [PreparedModRow]] = [:]

        for mod in sortedMods {
            modsMap[mod.id] = mod
            let linked = mod.maintenanceRuleId.flatMap { evaluationsMap[$0] }
            let row = PreparedModRow(modification: mod, linkedEvaluation: linked)
            preparedMods.append(row)
            groupedMods[mod.category, default: []].append(row)
        }
        self.modificationsById = modsMap
        self.modRows = preparedMods
        self.modRowsByCategory = groupedMods
    }

    public static func statusPresentation(for status: DueStatus) -> (label: String, systemImage: String) {
        switch status {
        case .ok:
            return ("OK", "checkmark.circle.fill")
        case .dueSoon:
            return ("Due Soon", "clock.fill")
        case .overdue:
            return ("Overdue", "exclamationmark.triangle.fill")
        case .unknown:
            return ("Unknown", "questionmark.circle")
        }
    }
}
