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
    public let scheduleSummaryText: String?
    public let reminderLeadDays: Int64?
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
        let calSummary: String?
        let calShortLabel: String?
        if let calValue = evaluation.rule.calendarIntervalValue,
           let calUnit = evaluation.rule.calendarIntervalUnit,
           let calAnchor = evaluation.rule.calendarAnchorDate {
            calSummary = Formatting.calendarScheduleSummary(
                value: calValue,
                unit: calUnit,
                anchorDate: calAnchor
            )
            calShortLabel = Formatting.calendarCadenceShortLabel(
                value: calValue,
                unit: calUnit
            )
        } else {
            calSummary = nil
            calShortLabel = nil
        }
        self.scheduleSummaryText = calSummary
        self.reminderLeadDays = evaluation.rule.reminderLeadDays
        self.dueDateText = evaluation.dueDate.map { dueIso in
            let formattedDue = Formatting.shortDisplayDate(fromIsoDate: dueIso)
            if let calShortLabel {
                return "Due \(formattedDue) · \(calShortLabel)"
            }
            return "Due \(formattedDue)"
        }
        self.notes = evaluation.rule.notes.flatMap { $0.isEmpty ? nil : $0 }
        let hasMileageInterval = evaluation.rule.intervalOdometer != nil
        let hasTimeInterval = evaluation.rule.intervalDays != nil || evaluation.rule.hasCalendarSchedule
        let expectsMileageDisplay = !hasTimeInterval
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
        let formattedDate = Formatting.shortDisplayDate(fromIsoDate: record.date)
        self.id = record.id
        self.kind = record.kind
        self.kindTitle = kindTitle
        self.kindSystemImage = record.kind == .repair ? "wrench.and.screwdriver" : "wrench"
        self.descriptionText = record.description
        self.costText = Formatting.cents(record.costCents)
        self.dateText = formattedDate
        self.metadataDateText = "\(kindTitle) · \(formattedDate)"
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
        self.dateText = Formatting.shortDisplayDate(fromIsoDate: entry.date)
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
        let startDisplay = Formatting.shortDisplayDate(fromIsoDate: segment.startDate)
        let endDisplay = Formatting.shortDisplayDate(fromIsoDate: segment.endDate)
        self.dateRangeText = "\(startDisplay) → \(endDisplay)"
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

    public init(entry: FuelEntry, precomputedUnitPriceMilliunits: Int64? = nil) {
        let unitPriceMilliunits = precomputedUnitPriceMilliunits
            ?? Formatting.effectiveUnitPriceMilliunits(
                totalCostCents: entry.costCents,
                volumeMilliunits: entry.fuelMilliunits
            )
        self.id = entry.id
        self.dateText = Formatting.shortDisplayDate(fromIsoDate: entry.date)
        self.costText = Formatting.cents(entry.costCents)
        self.odometerText = entry.odometer.map(Formatting.odometer)
        self.volumeText = "\(Formatting.milliunits(entry.fuelMilliunits)) gal"
        self.unitPriceText = unitPriceMilliunits.map { "$\(Formatting.milliunits($0)) /gal" }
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
        self.installDateText = Formatting.shortDisplayDate(fromIsoDate: modification.installDate)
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
    public let menuTitle: String
    public let odometerText: String?
    public let subtitleText: String?
    public let subtitle: String
    public let accessibilitySelectLabel: String
    public let accessibilityEditLabel: String
    public let icon: String
    public let colorHex: String
    public let isSelected: Bool

    public init(
        vehicle: Vehicle,
        isSelected: Bool,
        currentOdometerText: String?
    ) {
        let title = Formatting.vehicleTitle(vehicle)
        let menuTitle = title.count <= 25
            ? title.replacingOccurrences(of: " ", with: "\u{00A0}")
            : title
        let trimmedOdometer = currentOdometerText?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedOdometer = (trimmedOdometer?.isEmpty == false) ? trimmedOdometer : nil
        let trimmedPlate = vehicle.licensePlate?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedPlate = (trimmedPlate?.isEmpty == false) ? trimmedPlate : nil

        var subtitleParts: [String] = []
        if let resolvedOdometer {
            subtitleParts.append(resolvedOdometer)
        }
        if let resolvedPlate {
            subtitleParts.append(resolvedPlate)
        }

        let subtitleText = subtitleParts.isEmpty ? nil : subtitleParts.joined(separator: " · ")

        let subtitle: String
        if let subtitleText {
            subtitle = subtitleText
        } else if vehicle.year == nil {
            subtitle = "Equipment"
        } else {
            subtitle = isSelected ? "Active" : "Tap to select"
        }

        self.id = vehicle.id
        self.title = title
        self.menuTitle = menuTitle
        self.odometerText = resolvedOdometer
        self.subtitleText = subtitleText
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

    public static func buildList(
        from vehicles: [Vehicle],
        activeSnapshot: VehicleDashboardSnapshot?,
        odometerTextsByVehicleId: [Int64: String]
    ) -> [PreparedGarageVehicleRow] {
        let activeId = activeSnapshot?.vehicle.id
        return vehicles.map { vehicle in
            let isSelected = vehicle.id == activeId
            return PreparedGarageVehicleRow(
                vehicle: vehicle,
                isSelected: isSelected,
                currentOdometerText: odometerTextsByVehicleId[vehicle.id]
            )
        }
    }
}

public enum AnalyticsTimeRange: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case threeMonths = "3M"
    case sixMonths = "6M"
    case oneYear = "1Y"
    case all = "All"

    public var id: String { rawValue }
}

public struct PreparedFuelEconomyPoint: Equatable, Sendable, Identifiable {
    public let id: String
    public let isoDate: String
    public let date: Date
    public let shortDateLabel: String
    public let economy: Double
    public let economyText: String
    public let fuelVolume: Double
    public let volumeText: String
    public let distance: Int64
    public let distanceText: String

    public init(
        id: String,
        isoDate: String,
        date: Date,
        shortDateLabel: String,
        economy: Double,
        economyText: String,
        fuelVolume: Double,
        volumeText: String,
        distance: Int64,
        distanceText: String
    ) {
        self.id = id
        self.isoDate = isoDate
        self.date = date
        self.shortDateLabel = shortDateLabel
        self.economy = economy
        self.economyText = economyText
        self.fuelVolume = fuelVolume
        self.volumeText = volumeText
        self.distance = distance
        self.distanceText = distanceText
    }
}

public struct PreparedFuelPricePoint: Equatable, Sendable, Identifiable {
    public let id: Int64
    public let isoDate: String
    public let date: Date
    public let shortDateLabel: String
    public let unitPrice: Double
    public let priceText: String

    public init(
        id: Int64,
        isoDate: String,
        date: Date,
        shortDateLabel: String,
        unitPrice: Double,
        priceText: String
    ) {
        self.id = id
        self.isoDate = isoDate
        self.date = date
        self.shortDateLabel = shortDateLabel
        self.unitPrice = unitPrice
        self.priceText = priceText
    }
}

public struct PreparedMonthlyFuelSpend: Equatable, Sendable, Identifiable {
    public let id: String
    public let monthKey: String
    public let shortMonthLabel: String
    public let monthDate: Date
    public let totalSpendCents: Int64
    public let totalSpendDollars: Double
    public let totalSpendText: String
    public let fillCount: Int

    public init(
        monthKey: String,
        shortMonthLabel: String,
        monthDate: Date,
        totalSpendCents: Int64,
        totalSpendDollars: Double,
        totalSpendText: String,
        fillCount: Int
    ) {
        self.id = monthKey
        self.monthKey = monthKey
        self.shortMonthLabel = shortMonthLabel
        self.monthDate = monthDate
        self.totalSpendCents = totalSpendCents
        self.totalSpendDollars = totalSpendDollars
        self.totalSpendText = totalSpendText
        self.fillCount = fillCount
    }
}

public struct PreparedFuelRangeSlice: Equatable, Sendable {
    public let range: AnalyticsTimeRange
    public let points: [PreparedFuelEconomyPoint]
    public let averageEconomy: Double?
    public let averageEconomyText: String
    public let unitPricePoints: [PreparedFuelPricePoint]
    public let averageUnitPrice: Double?
    public let averageUnitPriceText: String
    public let monthlySpend: [PreparedMonthlyFuelSpend]
    public let totalSpendText: String

    public var hasEnoughEconomyData: Bool {
        points.count >= 2
    }

    public init(
        range: AnalyticsTimeRange,
        points: [PreparedFuelEconomyPoint],
        averageEconomy: Double?,
        averageEconomyText: String,
        unitPricePoints: [PreparedFuelPricePoint],
        averageUnitPrice: Double?,
        averageUnitPriceText: String,
        monthlySpend: [PreparedMonthlyFuelSpend],
        totalSpendText: String
    ) {
        self.range = range
        self.points = points
        self.averageEconomy = averageEconomy
        self.averageEconomyText = averageEconomyText
        self.unitPricePoints = unitPricePoints
        self.averageUnitPrice = averageUnitPrice
        self.averageUnitPriceText = averageUnitPriceText
        self.monthlySpend = monthlySpend
        self.totalSpendText = totalSpendText
    }

    public static func empty(for range: AnalyticsTimeRange) -> PreparedFuelRangeSlice {
        PreparedFuelRangeSlice(
            range: range,
            points: [],
            averageEconomy: nil,
            averageEconomyText: "--",
            unitPricePoints: [],
            averageUnitPrice: nil,
            averageUnitPriceText: "--",
            monthlySpend: [],
            totalSpendText: "$0.00"
        )
    }
}

public struct PreparedFuelAnalytics: Equatable, Sendable {
    public let slicesByRange: [AnalyticsTimeRange: PreparedFuelRangeSlice]
    public let unitPricePoints: [PreparedFuelPricePoint]
    public let averageUnitPrice: Double?
    public let averageUnitPriceText: String
    public let monthlySpend: [PreparedMonthlyFuelSpend]
    public let totalSpendText: String
    public let hasAnyFuelEntries: Bool

    public func slice(for range: AnalyticsTimeRange) -> PreparedFuelRangeSlice {
        slicesByRange[range] ?? .empty(for: range)
    }

    public init(
        slicesByRange: [AnalyticsTimeRange: PreparedFuelRangeSlice],
        unitPricePoints: [PreparedFuelPricePoint],
        averageUnitPrice: Double?,
        averageUnitPriceText: String,
        monthlySpend: [PreparedMonthlyFuelSpend],
        totalSpendText: String,
        hasAnyFuelEntries: Bool
    ) {
        self.slicesByRange = slicesByRange
        self.unitPricePoints = unitPricePoints
        self.averageUnitPrice = averageUnitPrice
        self.averageUnitPriceText = averageUnitPriceText
        self.monthlySpend = monthlySpend
        self.totalSpendText = totalSpendText
        self.hasAnyFuelEntries = hasAnyFuelEntries
    }
}

public enum OwnershipCostCategory: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case fuel = "Fuel"
    case service = "Service & Maintenance"
    case modifications = "Modifications"

    public var id: String { rawValue }
}

public struct PreparedOwnershipCostSlice: Equatable, Sendable, Identifiable {
    public var id: String { category.rawValue }
    public let category: OwnershipCostCategory
    public let totalCents: Int64
    public let dollars: Double
    public let formattedAmount: String
    public let sharePercent: Double
    public let formattedShare: String

    public init(
        category: OwnershipCostCategory,
        totalCents: Int64,
        dollars: Double,
        formattedAmount: String,
        sharePercent: Double,
        formattedShare: String
    ) {
        self.category = category
        self.totalCents = totalCents
        self.dollars = dollars
        self.formattedAmount = formattedAmount
        self.sharePercent = sharePercent
        self.formattedShare = formattedShare
    }
}

public struct PreparedModCategorySpend: Equatable, Sendable, Identifiable {
    public let id: String
    public let category: String
    public let totalCents: Int64
    public let dollars: Double
    public let formattedAmount: String
    public let modCount: UInt32
    public let partCountText: String

    public init(from row: PreparedBuildCategoryRow, totalCents: Int64) {
        self.id = row.id
        self.category = row.category
        self.totalCents = totalCents
        self.dollars = Double(totalCents) / 100.0
        self.formattedAmount = row.totalCostText
        self.modCount = row.modCount
        self.partCountText = row.partCountText
    }
}

public struct PreparedMonthlyVehicleActivity: Equatable, Sendable, Identifiable {
    public let id: String
    public let monthKey: String
    public let shortMonthLabel: String
    public let monthDate: Date
    public let distanceDriven: Int64
    public let distanceMiles: Double
    public let formattedDistance: String
    public let totalSpendCents: Int64
    public let totalSpendDollars: Double
    public let formattedSpend: String

    public init(
        monthKey: String,
        shortMonthLabel: String,
        monthDate: Date,
        distanceDriven: Int64,
        distanceMiles: Double,
        formattedDistance: String,
        totalSpendCents: Int64,
        totalSpendDollars: Double,
        formattedSpend: String
    ) {
        self.id = monthKey
        self.monthKey = monthKey
        self.shortMonthLabel = shortMonthLabel
        self.monthDate = monthDate
        self.distanceDriven = distanceDriven
        self.distanceMiles = distanceMiles
        self.formattedDistance = formattedDistance
        self.totalSpendCents = totalSpendCents
        self.totalSpendDollars = totalSpendDollars
        self.formattedSpend = formattedSpend
    }
}

public struct PreparedVehicleAnalytics: Equatable, Sendable {
    public let totalSpendCents: Int64
    public let totalSpendText: String
    public let trackedDistance: Int64
    public let costPerDistanceText: String
    public let categorySplitSummaryText: String
    public let ownershipSlices: [PreparedOwnershipCostSlice]
    public let modCategorySpend: [PreparedModCategorySpend]
    public let monthlyActivity: [PreparedMonthlyVehicleActivity]

    public var hasSpendData: Bool {
        totalSpendCents > 0
    }

    public init(
        totalSpendCents: Int64,
        totalSpendText: String,
        trackedDistance: Int64,
        costPerDistanceText: String,
        categorySplitSummaryText: String,
        ownershipSlices: [PreparedOwnershipCostSlice],
        modCategorySpend: [PreparedModCategorySpend],
        monthlyActivity: [PreparedMonthlyVehicleActivity]
    ) {
        self.totalSpendCents = totalSpendCents
        self.totalSpendText = totalSpendText
        self.trackedDistance = trackedDistance
        self.costPerDistanceText = costPerDistanceText
        self.categorySplitSummaryText = categorySplitSummaryText
        self.ownershipSlices = ownershipSlices
        self.modCategorySpend = modCategorySpend
        self.monthlyActivity = monthlyActivity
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

    // Precomputed Chart & Cost Analytics
    public let fuelAnalytics: PreparedFuelAnalytics
    public let vehicleAnalytics: PreparedVehicleAnalytics

    // O(1) lookup tables by ID for opening editor/completion sheets without linear scans
    public let evaluationsByRuleId: [Int64: MaintenanceEvaluation]
    public let serviceRecordsById: [Int64: ServiceRecord]
    public let odometerEntriesById: [Int64: OdometerEntry]
    public let fuelEntriesById: [Int64: FuelEntry]
    public let modificationsById: [Int64: Modification]

    public init(snapshot: VehicleDashboardSnapshot) {
        self.init(snapshot: snapshot, referenceDate: Formatting.todayIsoDateString())
    }

    public init(
        snapshot: VehicleDashboardSnapshot,
        referenceDate: String
    ) {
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
        var fuelUnitPricesById: [Int64: Int64] = [:]
        fuelUnitPricesById.reserveCapacity(sortedFuel.count)
        for entry in sortedFuel {
            fuelMap[entry.id] = entry
            let unitPriceMilli = Formatting.effectiveUnitPriceMilliunits(
                totalCostCents: entry.costCents,
                volumeMilliunits: entry.fuelMilliunits
            )
            if let unitPriceMilli, unitPriceMilli > 0 {
                fuelUnitPricesById[entry.id] = unitPriceMilli
            }
            preparedFuel.append(
                PreparedFuelRow(
                    entry: entry,
                    precomputedUnitPriceMilliunits: unitPriceMilli
                )
            )
        }
        self.fuelEntriesById = fuelMap
        self.fuelRows = preparedFuel

        // Modifications, category rollups, and O(1) linked rule resolution
        let summary = snapshot.buildCostSummary
        self.buildModCountText = "\(summary.modCount)"
        self.totalBuildCostText = Formatting.cents(summary.totalCostCents)
        let builtCategoryRows = summary.byCategory.map(PreparedBuildCategoryRow.init(categoryCost:))
        self.buildCategoryRows = builtCategoryRows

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

        let fuelEntriesChronological = Array(sortedFuel.reversed())
        self.fuelAnalytics = Self.buildFuelAnalytics(
            stats: stats,
            fuelEntriesChronological: fuelEntriesChronological,
            unitPricesByEntryId: fuelUnitPricesById,
            referenceDate: referenceDate
        )
        self.vehicleAnalytics = Self.buildVehicleAnalytics(
            fuelEntries: fuelEntriesChronological,
            serviceRecords: Array(sortedServices.reversed()),
            odometerEntries: Array(sortedOdometers.reversed()),
            modifications: Array(sortedMods.reversed()),
            fuelStats: stats,
            buildSummary: summary,
            buildCategoryRows: builtCategoryRows
        )
    }

    private static func buildFuelAnalytics(
        stats: FuelEconomyStats,
        fuelEntriesChronological: [FuelEntry],
        unitPricesByEntryId: [Int64: Int64],
        referenceDate: String
    ) -> PreparedFuelAnalytics {
        let validSegments = stats.segments
            .filter { $0.economyHundredths != nil }
            .sorted { ($0.endDate, $0.endOdometer) < ($1.endDate, $1.endOdometer) }

        let anchorDate = Formatting.parseIsoDate(referenceDate) ?? Formatting.todayIsoDateString()
        let cutoffByRange: [AnalyticsTimeRange: String?] = [
            .threeMonths: Formatting.isoDateByAddingMonths(-3, fromIsoDate: anchorDate),
            .sixMonths: Formatting.isoDateByAddingMonths(-6, fromIsoDate: anchorDate),
            .oneYear: Formatting.isoDateByAddingMonths(-12, fromIsoDate: anchorDate),
            .all: nil,
        ]

        var slices: [AnalyticsTimeRange: PreparedFuelRangeSlice] = [:]
        for range in AnalyticsTimeRange.allCases {
            let cutoff = cutoffByRange[range] ?? nil
            let rangedSegments = cutoff.map { minDate in
                validSegments.filter { $0.endDate >= minDate }
            } ?? validSegments

            var rangeDistance: Int64 = 0
            var rangeFuelMilliunits: Int64 = 0
            var economyPoints: [PreparedFuelEconomyPoint] = []
            economyPoints.reserveCapacity(rangedSegments.count)

            for (idx, segment) in rangedSegments.enumerated() {
                guard let economyHundredths = segment.economyHundredths,
                      let parsedDate = Formatting.date(fromIsoDate: segment.endDate) else {
                    continue
                }
                rangeDistance += segment.distance
                rangeFuelMilliunits += segment.fuelMilliunits
                let mpg = Double(economyHundredths) / 100.0
                economyPoints.append(
                    PreparedFuelEconomyPoint(
                        id: "\(range.rawValue)-\(idx)-\(segment.endDate)",
                        isoDate: segment.endDate,
                        date: parsedDate,
                        shortDateLabel: Formatting.shortDateLabel(fromIsoDate: segment.endDate),
                        economy: mpg,
                        economyText: "\(Formatting.economyHundredths(economyHundredths)) MPG",
                        fuelVolume: Double(segment.fuelMilliunits) / 1_000.0,
                        volumeText: "\(Formatting.milliunits(segment.fuelMilliunits)) gal",
                        distance: segment.distance,
                        distanceText: Formatting.odometer(segment.distance)
                    )
                )
            }

            let avgEconomyDouble: Double?
            let avgEconomyText: String
            if rangeFuelMilliunits > 0 && rangeDistance > 0 {
                // Weighted MPG across full-tank segments in hundredths (integer-safe half-up).
                let hundredths = (rangeDistance * 100_000 + rangeFuelMilliunits / 2) / rangeFuelMilliunits
                avgEconomyDouble = Double(hundredths) / 100.0
                avgEconomyText = "\(Formatting.economyHundredths(hundredths)) MPG"
            } else if let first = economyPoints.first, economyPoints.count == 1 {
                avgEconomyDouble = first.economy
                avgEconomyText = first.economyText
            } else {
                avgEconomyDouble = nil
                avgEconomyText = "--"
            }

            let rangedEntries = cutoff.map { minDate in
                fuelEntriesChronological.filter { $0.date >= minDate }
            } ?? fuelEntriesChronological

            var pricePoints: [PreparedFuelPricePoint] = []
            pricePoints.reserveCapacity(rangedEntries.count)
            var pricedCostCents: Int64 = 0
            var pricedFuelMilli: Int64 = 0
            var totalSpendCents: Int64 = 0

            var monthlyCostByKey: [String: (cents: Int64, fills: Int)] = [:]

            for entry in rangedEntries {
                totalSpendCents += entry.costCents
                let monthKey = String(entry.date.prefix(7))
                if monthKey.count == 7 {
                    var bucket = monthlyCostByKey[monthKey] ?? (0, 0)
                    bucket.cents += entry.costCents
                    bucket.fills += 1
                    monthlyCostByKey[monthKey] = bucket
                }

                if let unitPriceMilli = unitPricesByEntryId[entry.id],
                   unitPriceMilli > 0,
                   let parsedDate = Formatting.date(fromIsoDate: entry.date) {
                    pricedCostCents += entry.costCents
                    pricedFuelMilli += entry.fuelMilliunits
                    pricePoints.append(
                        PreparedFuelPricePoint(
                            id: entry.id,
                            isoDate: entry.date,
                            date: parsedDate,
                            shortDateLabel: Formatting.shortDateLabel(fromIsoDate: entry.date),
                            unitPrice: Double(unitPriceMilli) / 1_000.0,
                            priceText: "$\(Formatting.milliunits(unitPriceMilli)) /gal"
                        )
                    )
                }
            }

            let avgPriceDouble: Double?
            let avgPriceText: String
            if let weightedPriceMilli = Formatting.effectiveUnitPriceMilliunits(
                totalCostCents: pricedCostCents,
                volumeMilliunits: pricedFuelMilli
            ), weightedPriceMilli > 0 {
                avgPriceDouble = Double(weightedPriceMilli) / 1_000.0
                avgPriceText = "$\(Formatting.milliunits(weightedPriceMilli)) /gal"
            } else {
                avgPriceDouble = nil
                avgPriceText = "--"
            }

            let monthlySpend: [PreparedMonthlyFuelSpend] = monthlyCostByKey.keys.sorted().compactMap { key in
                guard let bucket = monthlyCostByKey[key],
                      let monthDate = Formatting.monthDate(fromMonthKey: key) else {
                    return nil
                }
                return PreparedMonthlyFuelSpend(
                    monthKey: key,
                    shortMonthLabel: Formatting.shortMonthLabel(fromMonthKey: key),
                    monthDate: monthDate,
                    totalSpendCents: bucket.cents,
                    totalSpendDollars: Double(bucket.cents) / 100.0,
                    totalSpendText: Formatting.cents(bucket.cents),
                    fillCount: bucket.fills
                )
            }

            slices[range] = PreparedFuelRangeSlice(
                range: range,
                points: economyPoints,
                averageEconomy: avgEconomyDouble,
                averageEconomyText: avgEconomyText,
                unitPricePoints: pricePoints,
                averageUnitPrice: avgPriceDouble,
                averageUnitPriceText: avgPriceText,
                monthlySpend: monthlySpend,
                totalSpendText: Formatting.cents(totalSpendCents)
            )
        }

        let allSlice = slices[.all] ?? .empty(for: .all)
        return PreparedFuelAnalytics(
            slicesByRange: slices,
            unitPricePoints: allSlice.unitPricePoints,
            averageUnitPrice: allSlice.averageUnitPrice,
            averageUnitPriceText: allSlice.averageUnitPriceText,
            monthlySpend: allSlice.monthlySpend,
            totalSpendText: allSlice.totalSpendText,
            hasAnyFuelEntries: !fuelEntriesChronological.isEmpty
        )
    }

    private static func buildVehicleAnalytics(
        fuelEntries: [FuelEntry],
        serviceRecords: [ServiceRecord],
        odometerEntries: [OdometerEntry],
        modifications: [Modification],
        fuelStats: FuelEconomyStats,
        buildSummary: BuildCostSummary,
        buildCategoryRows: [PreparedBuildCategoryRow]
    ) -> PreparedVehicleAnalytics {
        let fuelSpendCents = fuelStats.totalCostCents
        var serviceSpendCents: Int64 = 0
        for record in serviceRecords {
            serviceSpendCents += record.costCents
        }
        let modSpendCents = buildSummary.totalCostCents
        let totalSpendCents = fuelSpendCents + serviceSpendCents + modSpendCents

        let shareDenom = Double(totalSpendCents)
        let sliceInputs: [(OwnershipCostCategory, Int64)] = [
            (.fuel, fuelSpendCents),
            (.service, serviceSpendCents),
            (.modifications, modSpendCents),
        ]
        let ownershipSlices: [PreparedOwnershipCostSlice] = sliceInputs.map { category, cents in
            let share = totalSpendCents > 0 ? (Double(cents) / shareDenom) * 100.0 : 0.0
            return PreparedOwnershipCostSlice(
                category: category,
                totalCents: cents,
                dollars: Double(cents) / 100.0,
                formattedAmount: Formatting.cents(cents),
                sharePercent: share,
                formattedShare: Formatting.sharePercentDisplay(share)
            )
        }

        // Collect all (date, odometer) readings chronologically to compute vehicle span & monthly distance.
        var readings: [(date: String, odometer: Int64)] = []
        readings.reserveCapacity(
            odometerEntries.count + serviceRecords.count + fuelEntries.count + modifications.count
        )
        var monthlySpendByKey: [String: Int64] = [:]

        for entry in fuelEntries {
            let key = String(entry.date.prefix(7))
            if key.count == 7 {
                monthlySpendByKey[key, default: 0] += entry.costCents
            }
            if let odometer = entry.odometer {
                readings.append((entry.date, odometer))
            }
        }
        for record in serviceRecords {
            let key = String(record.date.prefix(7))
            if key.count == 7 {
                monthlySpendByKey[key, default: 0] += record.costCents
            }
            readings.append((record.date, record.odometer))
        }
        for entry in odometerEntries {
            readings.append((entry.date, entry.odometer))
        }
        for mod in modifications {
            let key = String(mod.installDate.prefix(7))
            if key.count == 7 {
                monthlySpendByKey[key, default: 0] += mod.costCents
            }
            if let odometer = mod.installOdometer {
                readings.append((mod.installDate, odometer))
            }
        }

        readings.sort { ($0.date, $0.odometer) < ($1.date, $1.odometer) }

        var monthlyDistanceByKey: [String: Int64] = [:]
        var minOdometer: Int64?
        var maxOdometer: Int64?
        var previousOdometer: Int64?
        for reading in readings {
            minOdometer = minOdometer.map { min($0, reading.odometer) } ?? reading.odometer
            maxOdometer = maxOdometer.map { max($0, reading.odometer) } ?? reading.odometer
            if let prev = previousOdometer, reading.odometer > prev {
                let delta = reading.odometer - prev
                let key = String(reading.date.prefix(7))
                if key.count == 7 {
                    monthlyDistanceByKey[key, default: 0] += delta
                }
            }
            if let prev = previousOdometer {
                previousOdometer = max(prev, reading.odometer)
            } else {
                previousOdometer = reading.odometer
            }
        }

        let odometerSpan: Int64 = {
            guard let low = minOdometer, let high = maxOdometer, high > low else {
                return 0
            }
            return high - low
        }()
        let trackedDistance = max(fuelStats.trackedDistance, odometerSpan)

        let costPerDistanceText: String
        if trackedDistance > 0 {
            let centsPerUnit = (totalSpendCents + trackedDistance / 2) / trackedDistance
            if totalSpendCents > 0 && centsPerUnit == 0 {
                costPerDistanceText = "<$0.01 /mi"
            } else {
                costPerDistanceText = "\(Formatting.cents(centsPerUnit)) /mi"
            }
        } else {
            costPerDistanceText = "—"
        }

        let centsByCategory = Dictionary(
            uniqueKeysWithValues: buildSummary.byCategory.map { ($0.category, $0.totalCostCents) }
        )
        let modCategorySpend = buildCategoryRows
            .map { row in
                PreparedModCategorySpend(
                    from: row,
                    totalCents: centsByCategory[row.category] ?? 0
                )
            }
            .sorted {
                if $0.totalCents != $1.totalCents {
                    return $0.totalCents > $1.totalCents
                }
                return $0.category < $1.category
            }

        let allMonthKeys = Set(monthlySpendByKey.keys).union(monthlyDistanceByKey.keys).sorted()
        let monthlyActivity: [PreparedMonthlyVehicleActivity] = allMonthKeys.compactMap { key in
            guard let monthDate = Formatting.monthDate(fromMonthKey: key) else {
                return nil
            }
            let distance = monthlyDistanceByKey[key] ?? 0
            let spendCents = monthlySpendByKey[key] ?? 0
            return PreparedMonthlyVehicleActivity(
                monthKey: key,
                shortMonthLabel: Formatting.shortMonthLabel(fromMonthKey: key),
                monthDate: monthDate,
                distanceDriven: distance,
                distanceMiles: Double(distance),
                formattedDistance: Formatting.odometer(distance),
                totalSpendCents: spendCents,
                totalSpendDollars: Double(spendCents) / 100.0,
                formattedSpend: Formatting.cents(spendCents)
            )
        }

        let splitSummary =
            "Fuel \(Formatting.cents(fuelSpendCents)) · Service \(Formatting.cents(serviceSpendCents)) · Mods \(Formatting.cents(modSpendCents))"

        return PreparedVehicleAnalytics(
            totalSpendCents: totalSpendCents,
            totalSpendText: Formatting.cents(totalSpendCents),
            trackedDistance: trackedDistance,
            costPerDistanceText: costPerDistanceText,
            categorySplitSummaryText: splitSummary,
            ownershipSlices: ownershipSlices,
            modCategorySpend: modCategorySpend,
            monthlyActivity: monthlyActivity
        )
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
