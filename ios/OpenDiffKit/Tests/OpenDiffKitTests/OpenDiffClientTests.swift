import Foundation
import OpenDiffKit
import XCTest

final class OpenDiffClientTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenDiffClientTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return dir
    }

    private func fileSystemPath(for url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { cString in
            cString.map { String(cString: $0) }
        } ?? url.path
    }

    func testInitialSelectionVehicleSwitchingAndVehicleCrud() throws {
        let tempDir = try makeTempDirectory()
        let dbPath = fileSystemPath(for: tempDir.appendingPathComponent("client.sqlite"))

        let client = try OpenDiffClient(path: dbPath, referenceDate: "2026-03-01")
        XCTAssertTrue(client.vehicles.isEmpty)
        XCTAssertNil(client.selectedVehicleId)
        XCTAssertNil(client.selectedVehicle)
        XCTAssertNil(client.currentOdometer)
        XCTAssertTrue(client.modifications.isEmpty)
        XCTAssertNil(client.buildCostSummary)
        XCTAssertEqual(client.pragmaStatus?.journalMode.lowercased(), "delete")

        let car = try client.createVehicle(
            NewVehicle(
                year: 2021,
                make: "Subaru",
                model: "Outback",
                licensePlate: "ABC-123",
                vin: nil,
                notes: nil,
                icon: "suv",
                colorHex: "#15803D"
            ),
            referenceDate: "2026-03-01"
        )
        XCTAssertEqual(client.selectedVehicleId, car.id)
        XCTAssertEqual(client.selectedVehicle, car)
        XCTAssertEqual(car.icon, "suv")
        XCTAssertEqual(car.colorHex, "#15803D")
        XCTAssertEqual(client.vehicles.count, 1)
        XCTAssertEqual(client.buildCostSummary?.totalCostCents, 0)
        XCTAssertEqual(client.buildCostSummary?.modCount, 0)

        let mower = try client.createVehicle(
            NewVehicle(
                year: nil,
                make: "Honda",
                model: "HRX217",
                licensePlate: nil,
                vin: nil,
                notes: "Mower",
                icon: "push_mower",
                colorHex: "#dc2626"
            ),
            referenceDate: "2026-03-01"
        )
        XCTAssertEqual(client.selectedVehicleId, mower.id)
        XCTAssertEqual(mower.icon, "push_mower")
        XCTAssertEqual(mower.colorHex, "#DC2626")
        XCTAssertEqual(client.vehicles.count, 2)

        // Add odometer entry strictly for the car, verify switching reflects per-vehicle state.
        try client.selectVehicle(car.id, referenceDate: "2026-03-01")
        _ = try client.createOdometerEntry(
            NewOdometerEntry(vehicleId: car.id, date: "2026-03-01", odometer: 32_500, notes: "Trip"),
            referenceDate: "2026-03-01"
        )
        XCTAssertEqual(client.currentOdometer, 32_500)
        XCTAssertEqual(client.odometerEntries.count, 1)

        try client.selectVehicle(mower.id, referenceDate: "2026-03-01")
        XCTAssertEqual(client.selectedVehicle, mower)
        XCTAssertNil(client.currentOdometer)
        XCTAssertTrue(client.odometerEntries.isEmpty)

        // Updating vehicle refreshes published list and keeps selection.
        let updatedMower = try client.updateVehicle(
            id: mower.id,
            input: UpdateVehicle(
                year: nil,
                make: "Honda",
                model: "HRX217VKA",
                licensePlate: nil,
                vin: "MAGA-1234",
                notes: "Updated",
                icon: "riding_mower",
                colorHex: "#d97706"
            ),
            referenceDate: "2026-03-01"
        )
        XCTAssertEqual(updatedMower.icon, "riding_mower")
        XCTAssertEqual(updatedMower.colorHex, "#D97706")
        XCTAssertEqual(client.selectedVehicle, updatedMower)

        // Deleting currently selected vehicle falls back to remaining vehicle.
        try client.deleteVehicle(id: mower.id, referenceDate: "2026-03-01")
        XCTAssertEqual(client.vehicles.count, 1)
        XCTAssertEqual(client.selectedVehicleId, car.id)
        XCTAssertEqual(client.currentOdometer, 32_500)

        // Selecting an unknown vehicle throws FfiError.NotFound and leaves state intact.
        do {
            try client.selectVehicle(999_999, referenceDate: "2026-03-01")
            XCTFail("Expected FfiError.NotFound")
        } catch let error as FfiError {
            XCTAssertEqual(error, .NotFound(entity: "Vehicle", id: 999_999))
        }
        XCTAssertEqual(client.selectedVehicleId, car.id)

        // Reopening with a fresh OpenDiffClient selects the first persisted vehicle automatically.
        let reopenedClient = try OpenDiffClient(path: dbPath, referenceDate: "2026-03-01")
        XCTAssertEqual(reopenedClient.vehicles.count, 1)
        XCTAssertEqual(reopenedClient.selectedVehicleId, car.id)
        XCTAssertEqual(reopenedClient.selectedVehicle?.icon, "suv")
        XCTAssertEqual(reopenedClient.selectedVehicle?.colorHex, "#15803D")
        XCTAssertEqual(reopenedClient.currentOdometer, 32_500)
    }

    func testRecordCrudAndDerivedStatsWorkflows() throws {
        let refDate = "2026-03-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let vehicle = try client.createVehicle(
            NewVehicle(
                year: 2020,
                make: "Toyota",
                model: "RAV4",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "suv",
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )

        // Service record CRUD
        let service = try client.createServiceRecord(
            NewServiceRecord(
                vehicleId: vehicle.id,
                date: "2026-01-15",
                odometer: 40_000,
                description: "Oil Change",
                costCents: 8_500,
                category: "Maintenance",
                notes: nil,
                kind: .service
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(service.kind, .service)
        XCTAssertEqual(client.serviceRecords.count, 1)
        XCTAssertEqual(client.currentOdometer, 40_000)

        let updatedService = try client.updateServiceRecord(
            id: service.id,
            input: UpdateServiceRecord(
                date: "2026-01-15",
                odometer: 40_000,
                description: "Full Synthetic Oil Change",
                costCents: 9_200,
                category: "Maintenance",
                notes: "0W-16",
                kind: .repair
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(updatedService.kind, .repair)
        XCTAssertEqual(client.serviceRecords.first, updatedService)

        // Odometer entry CRUD
        let odom = try client.createOdometerEntry(
            NewOdometerEntry(vehicleId: vehicle.id, date: "2026-02-15", odometer: 44_600, notes: nil),
            referenceDate: refDate
        )
        _ = try client.updateOdometerEntry(
            id: odom.id,
            input: UpdateOdometerEntry(date: "2026-02-15", odometer: 44_700, notes: "Verified"),
            referenceDate: refDate
        )
        XCTAssertEqual(client.odometerEntries.first?.odometer, 44_700)
        XCTAssertEqual(client.currentOdometer, 44_700)

        // Fuel entry CRUD & economy stats
        let f1 = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: vehicle.id,
                date: "2026-01-01",
                odometer: 40_000,
                fuelMilliunits: 12_000,
                costCents: 4_000,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        let f2 = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: vehicle.id,
                date: "2026-02-01",
                odometer: 40_300,
                fuelMilliunits: 10_000,
                costCents: 3_500,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        _ = try client.updateFuelEntry(
            id: f2.id,
            input: UpdateFuelEntry(
                date: "2026-02-01",
                odometer: 40_300,
                fuelMilliunits: 10_000,
                costCents: 3_600,
                isFullTank: true,
                missedFillUp: false,
                notes: "Shell"
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(client.fuelEntries.count, 2)
        XCTAssertEqual(client.fuelEconomyStats?.overallEconomyHundredths, 3_000)
        XCTAssertEqual(client.fuelEconomyStats?.totalCostCents, 7_600)

        // Maintenance rule CRUD & due evaluation
        let rule = try client.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: vehicle.id,
                name: "Oil Change",
                intervalOdometer: 5_000,
                intervalDays: 180,
                lastCompletedDate: "2026-01-01",
                lastCompletedOdometer: 40_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .miles
            ),
            referenceDate: refDate
        )
        XCTAssertTrue(rule.notificationsEnabled)
        XCTAssertEqual(rule.countdownDisplay, .miles)
        XCTAssertEqual(client.maintenanceEvaluations.count, 1)
        XCTAssertEqual(client.maintenanceEvaluations[0].status, .dueSoon)
        XCTAssertEqual(client.maintenanceEvaluations[0].odometerRemaining, 300)

        _ = try client.updateMaintenanceRule(
            id: rule.id,
            input: UpdateMaintenanceRule(
                name: "Severe Oil Change",
                intervalOdometer: 4_500,
                intervalDays: 180,
                lastCompletedDate: "2026-01-01",
                lastCompletedOdometer: 40_000,
                notes: "Winter interval",
                notificationsEnabled: false,
                countdownDisplay: .days
            ),
            referenceDate: refDate
        )
        XCTAssertFalse(client.maintenanceEvaluations[0].rule.notificationsEnabled)
        XCTAssertEqual(client.maintenanceEvaluations[0].rule.countdownDisplay, .days)
        XCTAssertEqual(client.maintenanceEvaluations[0].status, .overdue)
        XCTAssertEqual(client.maintenanceEvaluations[0].odometerRemaining, -200)

        // Delete operations keep client arrays & stats synchronized.
        try client.deleteMaintenanceRule(id: rule.id, referenceDate: refDate)
        XCTAssertTrue(client.maintenanceEvaluations.isEmpty)

        try client.deleteFuelEntry(id: f2.id, referenceDate: refDate)
        try client.deleteFuelEntry(id: f1.id, referenceDate: refDate)
        XCTAssertTrue(client.fuelEntries.isEmpty)
        XCTAssertEqual(client.fuelEconomyStats?.entryCount, 0)
        XCTAssertNil(client.fuelEconomyStats?.overallEconomyHundredths)

        try client.deleteOdometerEntry(id: odom.id, referenceDate: refDate)
        XCTAssertTrue(client.odometerEntries.isEmpty)
        XCTAssertEqual(client.currentOdometer, 40_000)

        try client.deleteServiceRecord(id: service.id, referenceDate: refDate)
        XCTAssertTrue(client.serviceRecords.isEmpty)
        XCTAssertNil(client.currentOdometer)
    }

    func testModificationsCrudBuildCostSummaryAndValidation() throws {
        let refDate = "2026-04-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)

        let wrx = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#2563EB"
            ),
            referenceDate: refDate
        )
        let miata = try client.createVehicle(
            NewVehicle(
                year: 1999,
                make: "Mazda",
                model: "MX-5",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "coupe",
                colorHex: "#DC2626"
            ),
            referenceDate: refDate
        )

        try client.selectVehicle(wrx.id, referenceDate: refDate)
        XCTAssertTrue(client.modifications.isEmpty)
        XCTAssertEqual(
            client.buildCostSummary,
            BuildCostSummary(totalCostCents: 0, modCount: 0, byCategory: [])
        )

        let coilovers = try client.createModification(
            NewModification(
                vehicleId: wrx.id,
                partName: "GTWORX Bilstein Cup Kit",
                brand: "Racecomp Engineering",
                category: "Suspension",
                installDate: "2026-02-10",
                installOdometer: 18_500,
                costCents: 145_000,
                notes: "Aligned -1.8 deg front camber",
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )
        let swayBar = try client.createModification(
            NewModification(
                vehicleId: wrx.id,
                partName: "22mm Rear Sway Bar",
                brand: "Whiteline",
                category: "Suspension",
                installDate: "2026-03-15",
                installOdometer: 19_200,
                costCents: 28_500,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )
        let intake = try client.createModification(
            NewModification(
                vehicleId: wrx.id,
                partName: "Cold Air Intake",
                brand: "GrimmSpeed",
                category: "Engine",
                installDate: "2026-01-05",
                installOdometer: 17_800,
                costCents: 37_900,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )

        // Chronological order: install_date DESC
        XCTAssertEqual(client.modifications.map(\.id), [swayBar.id, coilovers.id, intake.id])
        XCTAssertFalse(coilovers.createdAt.isEmpty)
        XCTAssertFalse(coilovers.updatedAt.isEmpty)

        // Build cost summary: total and per-category sorted descending by total cost
        XCTAssertEqual(
            client.buildCostSummary,
            BuildCostSummary(
                totalCostCents: 211_400,
                modCount: 3,
                byCategory: [
                    BuildCategoryCost(category: "Suspension", totalCostCents: 173_500, modCount: 2),
                    BuildCategoryCost(category: "Engine", totalCostCents: 37_900, modCount: 1),
                ]
            )
        )

        // Updating refreshes ordering, category rollups, and totals.
        let updatedIntake = try client.updateModification(
            id: intake.id,
            input: UpdateModification(
                partName: "StealthBox Intake + Tune",
                brand: "GrimmSpeed",
                category: "Powertrain",
                installDate: "2026-03-28",
                installOdometer: 19_600,
                costCents: 190_000,
                notes: "Dyno tuned",
                maintenanceRuleId: intake.maintenanceRuleId
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(updatedIntake.category, "Powertrain")
        XCTAssertEqual(client.modifications.map(\.id), [intake.id, swayBar.id, coilovers.id])
        XCTAssertEqual(
            client.buildCostSummary,
            BuildCostSummary(
                totalCostCents: 363_500,
                modCount: 3,
                byCategory: [
                    BuildCategoryCost(category: "Powertrain", totalCostCents: 190_000, modCount: 1),
                    BuildCategoryCost(category: "Suspension", totalCostCents: 173_500, modCount: 2),
                ]
            )
        )

        // Category query helper on database directly
        let suspensionOnly = try client.database.listModificationsByCategory(
            vehicleId: wrx.id,
            category: "Suspension"
        )
        XCTAssertEqual(suspensionOnly.map(\.id), [swayBar.id, coilovers.id])

        // Validation failures map cleanly to FfiError variants.
        do {
            _ = try client.createModification(
                NewModification(
                    vehicleId: wrx.id,
                    partName: "   ",
                    brand: nil,
                    category: "Aero",
                    installDate: "2026-03-20",
                    installOdometer: nil,
                    costCents: 5_000,
                    notes: nil,
                    maintenanceRuleId: nil
                ),
                referenceDate: refDate
            )
            XCTFail("Expected FfiError.Validation for blank part_name")
        } catch let error as FfiError {
            guard case let .Validation(field, _) = error else {
                XCTFail("Unexpected FfiError: \(error)")
                return
            }
            XCTAssertEqual(field, "part_name")
        }

        do {
            _ = try client.createModification(
                NewModification(
                    vehicleId: wrx.id,
                    partName: "Lip Spoiler",
                    brand: nil,
                    category: "Aero",
                    installDate: "03/20/2026",
                    installOdometer: nil,
                    costCents: 5_000,
                    notes: nil,
                    maintenanceRuleId: nil
                ),
                referenceDate: refDate
            )
            XCTFail("Expected FfiError.InvalidDate")
        } catch let error as FfiError {
            XCTAssertEqual(error, .InvalidDate(value: "03/20/2026"))
        }

        do {
            _ = try client.createModification(
                NewModification(
                    vehicleId: wrx.id,
                    partName: "Lip Spoiler",
                    brand: nil,
                    category: "Aero",
                    installDate: "2026-03-20",
                    installOdometer: nil,
                    costCents: -100,
                    notes: nil,
                    maintenanceRuleId: nil
                ),
                referenceDate: refDate
            )
            XCTFail("Expected FfiError.NegativeValue")
        } catch let error as FfiError {
            XCTAssertEqual(error, .NegativeValue(field: "cost_cents", value: -100))
        }

        // Switching to Miata clears WRX mods/summary.
        try client.selectVehicle(miata.id, referenceDate: refDate)
        XCTAssertTrue(client.modifications.isEmpty)
        XCTAssertEqual(
            client.buildCostSummary,
            BuildCostSummary(totalCostCents: 0, modCount: 0, byCategory: [])
        )

        // Switching back restores WRX mods; deleting one updates summary.
        try client.selectVehicle(wrx.id, referenceDate: refDate)
        try client.deleteModification(id: swayBar.id, referenceDate: refDate)
        XCTAssertEqual(client.modifications.map(\.id), [intake.id, coilovers.id])
        XCTAssertEqual(client.buildCostSummary?.totalCostCents, 335_000)
        XCTAssertEqual(client.buildCostSummary?.modCount, 2)

        // Deleting WRX cascades to its modifications and clears state when no vehicle remains after deleting Miata.
        try client.deleteVehicle(id: wrx.id, referenceDate: refDate)
        XCTAssertEqual(client.selectedVehicleId, miata.id)
        try client.deleteVehicle(id: miata.id, referenceDate: refDate)
        XCTAssertNil(client.selectedVehicleId)
        XCTAssertTrue(client.modifications.isEmpty)
        XCTAssertNil(client.buildCostSummary)
    }

    func testCreateModificationWithLinkedMaintenanceRuleAndUnlink() throws {
        let refDate = "2026-04-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)

        let wrx = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )
        _ = try client.createOdometerEntry(
            NewOdometerEntry(vehicleId: wrx.id, date: "2026-04-01", odometer: 24_600, notes: nil),
            referenceDate: refDate
        )

        let linked = try client.createModificationWithRule(
            NewModification(
                vehicleId: wrx.id,
                partName: "Stainless Steel Brake Lines",
                brand: "Goodridge",
                category: "Brakes",
                installDate: "2026-03-01",
                installOdometer: 20_000,
                costCents: 16_500,
                notes: nil,
                maintenanceRuleId: nil
            ),
            linkedRule: NewLinkedMaintenanceRule(
                serviceType: "Brake Fluid Flush",
                intervalMiles: 5_000,
                intervalMonths: 12,
                notes: "Motul RBF600",
                countdownDisplay: .both
            ),
            referenceDate: refDate
        )

        let rule = try XCTUnwrap(linked.maintenanceRule)
        XCTAssertEqual(linked.modification.maintenanceRuleId, rule.id)
        XCTAssertEqual(rule.name, "Brake Fluid Flush")
        XCTAssertEqual(rule.intervalOdometer, 5_000)
        XCTAssertEqual(rule.intervalDays, 360)
        XCTAssertEqual(rule.lastCompletedDate, "2026-03-01")
        XCTAssertEqual(rule.lastCompletedOdometer, 20_000)
        XCTAssertTrue(rule.notificationsEnabled)

        XCTAssertEqual(client.modifications.count, 1)
        XCTAssertEqual(client.modifications[0].maintenanceRuleId, rule.id)
        XCTAssertEqual(client.maintenanceEvaluations.count, 1)
        XCTAssertEqual(client.maintenanceEvaluations[0].rule.id, rule.id)
        XCTAssertEqual(client.maintenanceEvaluations[0].status, .dueSoon)
        XCTAssertEqual(client.maintenanceEvaluations[0].odometerRemaining, 400)

        // Crossing 25,000 mi transitions linked rule to overdue.
        _ = try client.createOdometerEntry(
            NewOdometerEntry(vehicleId: wrx.id, date: "2026-04-15", odometer: 25_200, notes: nil),
            referenceDate: refDate
        )
        XCTAssertEqual(client.maintenanceEvaluations[0].status, .overdue)
        XCTAssertEqual(client.maintenanceEvaluations[0].odometerRemaining, -200)

        // Validation error rolls back atomically.
        XCTAssertThrowsError(
            try client.createModificationWithRule(
                NewModification(
                    vehicleId: wrx.id,
                    partName: "Oil Cooler",
                    brand: nil,
                    category: "Engine",
                    installDate: "2026-04-10",
                    installOdometer: 25_100,
                    costCents: 42_000,
                    notes: nil,
                    maintenanceRuleId: nil
                ),
                linkedRule: NewLinkedMaintenanceRule(
                    serviceType: nil,
                    intervalMiles: nil,
                    intervalMonths: nil,
                    notes: nil,
                    countdownDisplay: .both
                ),
                referenceDate: refDate
            )
        )
        XCTAssertEqual(client.modifications.count, 1)
        XCTAssertEqual(client.maintenanceEvaluations.count, 1)

        // Deleting the maintenance rule unlinks the modification via ON DELETE SET NULL.
        try client.deleteMaintenanceRule(id: rule.id, referenceDate: refDate)
        XCTAssertTrue(client.maintenanceEvaluations.isEmpty)
        XCTAssertEqual(client.modifications.count, 1)
        XCTAssertNil(client.modifications[0].maintenanceRuleId)
    }

    func testCsvImportUpdatesClientStateAndErrorFormatting() throws {
        let tempDir = try makeTempDirectory()
        let csvURL = tempDir.appendingPathComponent("lubelogger-odometer.csv")
        let csvBody = """
        Date,Odometer,Notes
        03/05/2026,"45,100",Spring check
        """
        try csvBody.write(to: csvURL, atomically: true, encoding: .utf8)

        let client = try OpenDiffClient.openInMemory(referenceDate: "2026-03-10")
        let vehicle = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Ford",
                model: "Bronco",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "suv",
                colorHex: "#EA580C"
            ),
            referenceDate: "2026-03-10"
        )

        let fileSummary = try client.importLubeLoggerCsvFile(
            vehicleId: vehicle.id,
            path: fileSystemPath(for: csvURL),
            kindOverride: nil,
            referenceDate: "2026-03-10"
        )
        XCTAssertEqual(fileSummary.kind, .odometer)
        XCTAssertEqual(fileSummary.importedCount, 1)
        XCTAssertEqual(fileSummary.skippedDuplicates, 0)
        XCTAssertEqual(client.lastImportSummary, fileSummary)
        XCTAssertEqual(client.odometerEntries.count, 1)
        XCTAssertEqual(client.currentOdometer, 45_100)

        let duplicateBytesSummary = try client.importLubeLoggerCsv(
            vehicleId: vehicle.id,
            csvData: Data(csvBody.utf8),
            kindOverride: .odometer,
            referenceDate: "2026-03-10"
        )
        XCTAssertEqual(duplicateBytesSummary.importedCount, 0)
        XCTAssertEqual(duplicateBytesSummary.skippedDuplicates, 1)
        XCTAssertEqual(client.lastImportSummary, duplicateBytesSummary)

        // Verify FfiError human-readable formatting across surfaced errors and variants.
        do {
            _ = try client.createServiceRecord(
                NewServiceRecord(
                    vehicleId: vehicle.id,
                    date: "03/05/2026",
                    odometer: 45_200,
                    description: "Alignment",
                    costCents: 12_000,
                    category: nil,
                    notes: nil,
                    kind: .service
                ),
                referenceDate: "2026-03-10"
            )
            XCTFail("Expected InvalidDate error")
        } catch {
            XCTAssertEqual(
                client.describeError(error),
                "Invalid date '03/05/2026'. Expected YYYY-MM-DD format."
            )
        }

        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.Database(message: "disk I/O")),
            "Database error: disk I/O"
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.Io(message: "missing file")),
            "File error: missing file"
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.Csv(message: "empty header")),
            "CSV format error: empty header"
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.CsvImport(row: 3, message: "bad cost")),
            "CSV import failed at row 3: bad cost"
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.NegativeValue(field: "cost_cents", value: -10)),
            "Negative value (-10) is not allowed for cost_cents."
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.Validation(field: "year", message: "out of range")),
            "Invalid year: out of range"
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.NotFound(entity: "Vehicle", id: 42)),
            "Vehicle #42 was not found."
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.UnsupportedSchemaVersion(version: 9, maxSupported: 3)),
            "Database schema v9 is newer than supported v3."
        )
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.LockPoisoned(message: "mutex poisoned")),
            "Database lock error: mutex poisoned"
        )
    }

    func testParseFuelReceiptOverFfiAndClientPersistence() throws {
        // Pump LCD display with 9/10 pricing, date, and odometer
        let pumpText = """
        SALE $ 48.72
        GALLONS 13.924
        PRICE/GAL $3.49 9/10
        DATE 03/15/2026
        ODO 45,120
        """
        let parsedPump = parseFuelReceipt(rawText: pumpText)
        XCTAssertEqual(
            parsedPump,
            ParsedFuelReceipt(
                totalCostCents: 4_872,
                volumeMilliunits: 13_924,
                unitPriceMilliunits: 3_499,
                odometer: 45_120,
                date: "2026-03-15",
                mathConsistent: true
            )
        )
        XCTAssertEqual(OpenDiffClient.parseFuelReceipt(pumpText), parsedPump)

        // Thermal receipt with subtotal/tax/total and @ inline qty/price
        let receiptText = """
        SHELL STATION #412
        DATE 2026-03-22
        UNLEADED 11.500 GAL @ $3.899
        SUBTOTAL $44.84
        TAX $0.00
        TOTAL $44.84
        ODO 88450
        """
        let parsedReceipt = OpenDiffClient.parseFuelReceipt(receiptText)
        XCTAssertEqual(parsedReceipt.totalCostCents, 4_484)
        XCTAssertEqual(parsedReceipt.volumeMilliunits, 11_500)
        XCTAssertEqual(parsedReceipt.unitPriceMilliunits, 3_899)
        XCTAssertEqual(parsedReceipt.odometer, 88_450)
        XCTAssertEqual(parsedReceipt.date, "2026-03-22")
        XCTAssertEqual(parsedReceipt.mathConsistent, true)

        // Math mismatch (> 2 cents difference)
        let mismatch = OpenDiffClient.parseFuelReceipt("TOTAL $55.00\nGAL 12.000\nPRICE/GAL $3.500")
        XCTAssertEqual(mismatch.totalCostCents, 5_500)
        XCTAssertEqual(mismatch.volumeMilliunits, 12_000)
        XCTAssertEqual(mismatch.unitPriceMilliunits, 3_500)
        XCTAssertEqual(mismatch.mathConsistent, false)

        // Partial 2-field extraction infers the 3rd field and leaves mathConsistent nil
        let inferred = OpenDiffClient.parseFuelReceipt("SALE $35.00\nPRICE/GAL $3.500")
        XCTAssertEqual(inferred.volumeMilliunits, 10_000)
        XCTAssertNil(inferred.mathConsistent)

        // Verify float-free pre-fill round-trip into OpenDiffClient
        let client = try OpenDiffClient.openInMemory(referenceDate: "2026-03-22")
        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: "2026-03-22"
        )
        let formattedCost = Formatting.editableDollars(fromCents: parsedPump.totalCostCents!)
        let formattedFuel = Formatting.milliunits(parsedPump.volumeMilliunits!)
        XCTAssertEqual(formattedCost, "48.72")
        XCTAssertEqual(formattedFuel, "13.924")

        let saved = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: parsedPump.date!,
                odometer: parsedPump.odometer!,
                fuelMilliunits: Formatting.parseDecimalToMilliunits(formattedFuel)!,
                costCents: Formatting.parseCurrencyToCents(formattedCost)!,
                isFullTank: true,
                missedFillUp: false,
                notes: "Scanned pump"
            ),
            referenceDate: "2026-03-22"
        )
        XCTAssertEqual(saved.costCents, 4_872)
        XCTAssertEqual(saved.fuelMilliunits, 13_924)
        XCTAssertEqual(client.currentOdometer, 45_120)
    }

    func testExportVehicleMarkdownAndJsonOverFfi() throws {
        let refDate = "2026-04-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: "WRX-22",
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#2563EB"
            ),
            referenceDate: refDate
        )

        _ = try client.createServiceRecord(
            NewServiceRecord(
                vehicleId: car.id,
                date: "2026-02-01",
                odometer: 18_500,
                description: "Transmission Fluid",
                costCents: 14_500,
                category: "Drivetrain",
                notes: nil,
                kind: .service
            ),
            referenceDate: refDate
        )
        _ = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-02-10",
                odometer: 18_600,
                fuelMilliunits: 12_000,
                costCents: 4_500,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        _ = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-02-20",
                odometer: 18_900,
                fuelMilliunits: 10_000,
                costCents: 3_800,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        _ = try client.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: car.id,
                name: "Engine Oil",
                intervalOdometer: 3_000,
                intervalDays: 180,
                lastCompletedDate: "2026-02-01",
                lastCompletedOdometer: 18_500,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .both
            ),
            referenceDate: refDate
        )
        _ = try client.createModification(
            NewModification(
                vehicleId: car.id,
                partName: "Rear Sway Bar",
                brand: "Whiteline",
                category: "Suspension",
                installDate: "2026-03-01",
                installOdometer: 18_950,
                costCents: 28_500,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )

        let markdown = try client.exportVehicleMarkdown(vehicleId: car.id)
        XCTAssertTrue(markdown.contains("# Vehicle Build & Service Sheet: 2022 Subaru WRX"))
        XCTAssertTrue(markdown.contains("- **Latest Odometer:** 18,950 mi"))
        XCTAssertTrue(markdown.contains("- **Overall Economy:** 30.00 MPG"))
        XCTAssertTrue(markdown.contains("Engine Oil"))
        XCTAssertTrue(markdown.contains("Transmission Fluid"))
        XCTAssertTrue(markdown.contains("Rear Sway Bar"))
        XCTAssertTrue(markdown.contains("$285.00"))

        let json = try client.exportVehicleJson(vehicleId: car.id)
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        XCTAssertNotNil(object)
        XCTAssertEqual((object?["service_records"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual((object?["modifications"] as? [[String: Any]])?.count, 1)

        XCTAssertThrowsError(try client.exportVehicleMarkdown(vehicleId: 999_999)) { error in
            XCTAssertEqual(error as? FfiError, .NotFound(entity: "Vehicle", id: 999_999))
        }
        XCTAssertEqual(
            OpenDiffClient.describeError(FfiError.Json(message: "encode failed")),
            "JSON export error: encode failed"
        )
    }

    func testExportVehiclePdfOverFfi() throws {
        let refDate = "2026-04-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: "WRX-22",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )

        _ = try client.createServiceRecord(
            NewServiceRecord(
                vehicleId: car.id,
                date: "2026-02-01",
                odometer: 18_500,
                description: "Transmission Fluid",
                costCents: 14_500,
                category: "Drivetrain",
                notes: nil,
                kind: .service
            ),
            referenceDate: refDate
        )
        _ = try client.createModification(
            NewModification(
                vehicleId: car.id,
                partName: "Rear Sway Bar",
                brand: "Whiteline",
                category: "Suspension",
                installDate: "2026-03-01",
                installOdometer: 18_950,
                costCents: 28_500,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )

        let pdfData = try client.exportVehiclePdf(vehicleId: car.id)
        XCTAssertFalse(pdfData.isEmpty)
        XCTAssertEqual(String(decoding: pdfData.prefix(9), as: UTF8.self), "%PDF-1.4\n")
        let pdfText = String(decoding: pdfData, as: UTF8.self)
        XCTAssertTrue(pdfText.contains("%%EOF"))
        XCTAssertTrue(pdfText.contains("2022 Subaru WRX"))
        XCTAssertTrue(pdfText.contains("Rear Sway Bar"))

        XCTAssertThrowsError(try client.exportVehiclePdf(vehicleId: 999_999)) { error in
            XCTAssertEqual(error as? FfiError, .NotFound(entity: "Vehicle", id: 999_999))
        }
    }

    func testGlobalOdometerPropagationFromModificationsAndMaintenanceEvaluation() throws {
        let refDate = "2026-04-01"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let car = try client.createVehicle(
            NewVehicle(
                year: 2020,
                make: "Toyota",
                model: "Tacoma",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "truck",
                colorHex: "#64748B"
            ),
            referenceDate: refDate
        )

        _ = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-03-01",
                odometer: 50_000,
                fuelMilliunits: 14_000,
                costCents: 4_900,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        _ = try client.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: car.id,
                name: "Diff Fluid",
                intervalOdometer: 30_000,
                intervalDays: nil,
                lastCompletedDate: "2026-03-01",
                lastCompletedOdometer: 50_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .miles
            ),
            referenceDate: refDate
        )

        XCTAssertEqual(client.currentOdometer, 50_000)
        XCTAssertEqual(client.maintenanceEvaluations.first?.status, .ok)

        let mod = try client.createModification(
            NewModification(
                vehicleId: car.id,
                partName: "Rear Locker Cover",
                brand: "ARB",
                category: "Drivetrain",
                installDate: "2026-03-15",
                installOdometer: 100_000,
                costCents: 35_000,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(client.currentOdometer, 100_000)
        XCTAssertEqual(client.maintenanceEvaluations.first?.status, .overdue)
        XCTAssertEqual(client.maintenanceEvaluations.first?.odometerRemaining, -20_000)

        _ = try client.updateModification(
            id: mod.id,
            input: UpdateModification(
                partName: mod.partName,
                brand: mod.brand,
                category: mod.category,
                installDate: mod.installDate,
                installOdometer: 52_000,
                costCents: mod.costCents,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(client.currentOdometer, 52_000)
        XCTAssertEqual(client.maintenanceEvaluations.first?.status, .ok)
        XCTAssertEqual(client.maintenanceEvaluations.first?.odometerRemaining, 28_000)

        try client.deleteModification(id: mod.id, referenceDate: refDate)
        XCTAssertEqual(client.currentOdometer, 50_000)
    }

    func testSpatialOcrBlocksAndEffectiveUnitPriceOverFfi() {
        let blocks = [
            OcrTextBlock(text: "CAR WASH $9.99", xMilli: 80, yMilli: 900, widthMilli: 700, heightMilli: 24, confidenceMilli: 920),
            OcrTextBlock(text: "THIS SALE", xMilli: 140, yMilli: 780, widthMilli: 240, heightMilli: 28, confidenceMilli: 970),
            OcrTextBlock(text: "$", xMilli: 140, yMilli: 670, widthMilli: 40, heightMilli: 95, confidenceMilli: 990),
            OcrTextBlock(text: "48.72", xMilli: 195, yMilli: 670, widthMilli: 260, heightMilli: 95, confidenceMilli: 990),
            OcrTextBlock(text: "GALLONS", xMilli: 140, yMilli: 605, widthMilli: 220, heightMilli: 25, confidenceMilli: 970),
            OcrTextBlock(text: "13.924", xMilli: 140, yMilli: 500, widthMilli: 300, heightMilli: 95, confidenceMilli: 990),
            OcrTextBlock(text: "87 $3.19 9/10", xMilli: 60, yMilli: 210, widthMilli: 180, heightMilli: 32, confidenceMilli: 950),
            OcrTextBlock(text: "89 $3.49 9/10", xMilli: 280, yMilli: 210, widthMilli: 180, heightMilli: 32, confidenceMilli: 950),
            OcrTextBlock(text: "93 $3.89 9/10", xMilli: 500, yMilli: 210, widthMilli: 180, heightMilli: 32, confidenceMilli: 950)
        ]

        let parsed = OpenDiffClient.parseFuelReceiptBlocks(blocks)
        XCTAssertEqual(parsed.totalCostCents, 4_872)
        XCTAssertEqual(parsed.volumeMilliunits, 13_924)
        XCTAssertEqual(parsed.unitPriceMilliunits, 3_499)
        XCTAssertEqual(parsed.mathConsistent, true)

        XCTAssertEqual(
            OpenDiffClient.effectiveUnitPriceMilliunits(totalCostCents: 4_874, volumeMilliunits: 12_500),
            3_899
        )
    }

    func testUnifiedCsvLubeLoggerExportRoundTripAndJsonRestore() throws {
        let refDate = "2026-04-01"
        let source = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let car = try source.createVehicle(
            NewVehicle(
                year: 2023,
                make: "Mazda",
                model: "MX-5",
                licensePlate: "ND2-RF",
                vin: "JM1NDAL7XP0123456",
                notes: "Weekend roadster",
                icon: "coupe",
                colorHex: "#EAE4D7"
            ),
            referenceDate: refDate
        )

        _ = try source.createOdometerEntry(
            NewOdometerEntry(vehicleId: car.id, date: "2026-01-05", odometer: 12_000, notes: "Baseline"),
            referenceDate: refDate
        )
        _ = try source.createServiceRecord(
            NewServiceRecord(
                vehicleId: car.id,
                date: "2026-01-10",
                odometer: 12_200,
                description: "Engine Oil",
                costCents: 8_950,
                category: "Maintenance",
                notes: "0W-20",
                kind: .service
            ),
            referenceDate: refDate
        )
        _ = try source.createServiceRecord(
            NewServiceRecord(
                vehicleId: car.id,
                date: "2026-01-15",
                odometer: 12_350,
                description: "Alternator Replacement",
                costCents: 64_000,
                category: "Electrical",
                notes: "OEM remanufactured",
                kind: .repair
            ),
            referenceDate: refDate
        )
        _ = try source.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-01-20",
                odometer: 12_500,
                fuelMilliunits: 10_250,
                costCents: 4_120,
                isFullTank: true,
                missedFillUp: false,
                notes: "Shell 93"
            ),
            referenceDate: refDate
        )
        let linkedMod = try source.createModificationWithRule(
            NewModification(
                vehicleId: car.id,
                partName: "Good-Win Race Single",
                brand: "Good-Win Racing",
                category: "Exhaust",
                installDate: "2026-02-01",
                installOdometer: 12_800,
                costCents: 54_900,
                notes: "Stainless muffler",
                maintenanceRuleId: nil
            ),
            linkedRule: NewLinkedMaintenanceRule(
                serviceType: "Exhaust Hanger Check",
                intervalMiles: 5_000,
                intervalMonths: 12,
                notes: nil,
                countdownDisplay: .days
            ),
            referenceDate: refDate
        )

        let unifiedCsv = try source.exportVehicleUnifiedCsv(vehicleId: car.id)
        XCTAssertTrue(unifiedCsv.contains("record_type,id,date,odometer,title_or_description,brand,category,cost_usd,cost_cents,fuel_units,fuel_milliunits,is_full_tank,missed_fill_up,maintenance_rule_id,notes"))
        XCTAssertTrue(unifiedCsv.contains("mod,\(linkedMod.modification.id),2026-02-01,12800,Good-Win Race Single"))
        XCTAssertTrue(unifiedCsv.contains("549.00"))
        XCTAssertTrue(unifiedCsv.contains("10.250"))

        let lubeExports = try source.exportLubeLoggerCsvs(vehicleId: car.id)
        XCTAssertTrue(lubeExports.fuelCsv.contains("Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes"))
        XCTAssertTrue(lubeExports.serviceCsv.contains("Date,Odometer,Description,Cost,Category,Notes"))
        XCTAssertTrue(lubeExports.serviceCsv.contains("Engine Oil"))
        XCTAssertFalse(lubeExports.serviceCsv.contains("Alternator Replacement"))
        XCTAssertTrue(lubeExports.repairsCsv.contains("Date,Odometer,Description,Cost,Category,Notes"))
        XCTAssertTrue(lubeExports.repairsCsv.contains("Alternator Replacement"))
        XCTAssertFalse(lubeExports.repairsCsv.contains("Engine Oil"))
        XCTAssertTrue(lubeExports.upgradesCsv.contains("Date,Odometer,Description,Brand,Category,Cost,Notes"))
        XCTAssertTrue(lubeExports.odometerCsv.contains("Date,Odometer,Notes"))

        // Round-trip all 5 LubeLogger CSVs into a fresh vehicle
        let csvDest = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let clone = try csvDest.createVehicle(
            NewVehicle(
                year: 2023,
                make: "Mazda",
                model: "MX-5",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "coupe",
                colorHex: "#EAE4D7"
            ),
            referenceDate: refDate
        )
        let fuelSummary = try csvDest.importLubeLoggerCsv(
            vehicleId: clone.id,
            csvData: Data(lubeExports.fuelCsv.utf8),
            kindOverride: .fuel,
            referenceDate: refDate
        )
        let serviceSummary = try csvDest.importLubeLoggerCsv(
            vehicleId: clone.id,
            csvData: Data(lubeExports.serviceCsv.utf8),
            kindOverride: .service,
            referenceDate: refDate
        )
        let repairSummary = try csvDest.importLubeLoggerCsv(
            vehicleId: clone.id,
            csvData: Data(lubeExports.repairsCsv.utf8),
            kindOverride: .repair,
            referenceDate: refDate
        )
        let upgradeSummary = try csvDest.importLubeLoggerCsv(
            vehicleId: clone.id,
            csvData: Data(lubeExports.upgradesCsv.utf8),
            kindOverride: .upgrade,
            referenceDate: refDate
        )
        let odometerSummary = try csvDest.importLubeLoggerCsv(
            vehicleId: clone.id,
            csvData: Data(lubeExports.odometerCsv.utf8),
            kindOverride: .odometer,
            referenceDate: refDate
        )
        XCTAssertEqual(fuelSummary.importedCount, 1)
        XCTAssertEqual(serviceSummary.importedCount, 1)
        XCTAssertEqual(repairSummary.kind, .repair)
        XCTAssertEqual(repairSummary.importedCount, 1)
        XCTAssertEqual(upgradeSummary.kind, .upgrade)
        XCTAssertEqual(upgradeSummary.importedCount, 1)
        XCTAssertEqual(odometerSummary.importedCount, 1)
        XCTAssertEqual(csvDest.serviceRecords.first(where: { $0.description == "Engine Oil" })?.kind, .service)
        XCTAssertEqual(csvDest.serviceRecords.first(where: { $0.description == "Alternator Replacement" })?.kind, .repair)
        XCTAssertEqual(csvDest.modifications.first?.partName, "Good-Win Race Single")
        XCTAssertEqual(csvDest.modifications.first?.brand, "Good-Win Racing")
        XCTAssertEqual(csvDest.modifications.first?.category, "Exhaust")

        // JSON backup restore + duplicate-safe second pass
        let jsonBackup = try source.exportVehicleJson(vehicleId: car.id)
        let restoreClient = try OpenDiffClient.openInMemory(referenceDate: refDate)
        let firstRestore = try restoreClient.importVehicleJson(jsonBackup, referenceDate: refDate)
        XCTAssertTrue(firstRestore.createdVehicle)
        XCTAssertEqual(restoreClient.selectedVehicle?.icon, "coupe")
        XCTAssertEqual(restoreClient.selectedVehicle?.colorHex, "#EAE4D7")
        XCTAssertEqual(firstRestore.importedServiceRecords, 2)
        XCTAssertEqual(firstRestore.importedOdometerEntries, 1)
        XCTAssertEqual(firstRestore.importedFuelEntries, 1)
        XCTAssertEqual(firstRestore.importedMaintenanceRules, 1)
        XCTAssertEqual(firstRestore.importedModifications, 1)
        XCTAssertEqual(firstRestore.skippedDuplicates, 0)
        XCTAssertEqual(restoreClient.serviceRecords.first(where: { $0.description == "Engine Oil" })?.kind, .service)
        XCTAssertEqual(restoreClient.serviceRecords.first(where: { $0.description == "Alternator Replacement" })?.kind, .repair)
        XCTAssertEqual(restoreClient.currentOdometer, 12_800)
        XCTAssertNotNil(restoreClient.modifications.first?.maintenanceRuleId)

        let secondRestore = try restoreClient.importVehicleJson(jsonBackup, referenceDate: refDate)
        XCTAssertFalse(secondRestore.createdVehicle)
        XCTAssertEqual(secondRestore.vehicleId, firstRestore.vehicleId)
        XCTAssertEqual(secondRestore.importedModifications, 0)
        XCTAssertEqual(secondRestore.skippedDuplicates, 6)
    }

    func testOptionalFuelOdometerAndBezelDollarOcrOverFfi() throws {
        let refDate = "2026-04-15"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)
        XCTAssertEqual(currentSchemaVersion(), 9)
        XCTAssertEqual(client.pragmaStatus?.userVersion, 9)

        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )

        // Create fuel entry without odometer (e.g. gas pump scan)
        let f1 = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-04-10",
                odometer: nil,
                fuelMilliunits: 23_683,
                costCents: 4_000,
                isFullTank: true,
                missedFillUp: false,
                notes: "Bezel scan"
            ),
            referenceDate: refDate
        )
        XCTAssertNil(f1.odometer)
        XCTAssertNil(client.currentOdometer)
        XCTAssertEqual(client.fuelEconomyStats?.entryCount, 1)
        XCTAssertEqual(client.fuelEconomyStats?.totalCostCents, 4_000)

        // Edit fuel entry to add odometer, verify odometer propagates
        let f1Updated = try client.updateFuelEntry(
            id: f1.id,
            input: UpdateFuelEntry(
                date: "2026-04-10",
                odometer: 45_200,
                fuelMilliunits: 23_683,
                costCents: 4_000,
                isFullTank: true,
                missedFillUp: false,
                notes: "Added odometer"
            ),
            referenceDate: refDate
        )
        XCTAssertEqual(f1Updated.odometer, 45_200)
        XCTAssertEqual(client.currentOdometer, 45_200)

        // Wide bezel $ + stacked dual-register layout without PPG
        let bezelBlocks = [
            OcrTextBlock(text: "$", xMilli: 70, yMilli: 755, widthMilli: 45, heightMilli: 110, confidenceMilli: 960),
            OcrTextBlock(text: "40.00", xMilli: 410, yMilli: 740, widthMilli: 340, heightMilli: 120, confidenceMilli: 990),
            OcrTextBlock(text: "THIS SALE", xMilli: 160, yMilli: 670, widthMilli: 390, heightMilli: 34, confidenceMilli: 970),
            OcrTextBlock(text: "23.683", xMilli: 400, yMilli: 500, widthMilli: 350, heightMilli: 118, confidenceMilli: 990),
            OcrTextBlock(text: "GALLONS", xMilli: 165, yMilli: 435, widthMilli: 370, heightMilli: 34, confidenceMilli: 970),
        ]
        let parsed = OpenDiffClient.parseFuelReceiptBlocks(bezelBlocks)
        XCTAssertEqual(parsed.totalCostCents, 4_000)
        XCTAssertEqual(parsed.volumeMilliunits, 23_683)
        XCTAssertNil(parsed.unitPriceMilliunits)
        XCTAssertNil(parsed.mathConsistent)
    }

    func testSnapshotApisAndNotFoundOverFfi() throws {
        let refDate = "2026-04-15"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)

        let emptyBootstrap = try client.database.getAppSnapshotAsOf(
            activeVehicleId: nil,
            referenceDate: refDate
        )
        XCTAssertTrue(emptyBootstrap.vehicles.isEmpty)
        XCTAssertNil(emptyBootstrap.activeSnapshot)

        let car = try client.createVehicle(
            NewVehicle(
                year: 2021,
                make: "Subaru",
                model: "Outback",
                licensePlate: "OBK-21",
                vin: nil,
                notes: nil,
                icon: "suv",
                colorHex: "#15803D"
            ),
            referenceDate: refDate
        )
        let mower = try client.createVehicle(
            NewVehicle(
                year: nil,
                make: "Honda",
                model: "HRX217",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "push_mower",
                colorHex: "#DC2626"
            ),
            referenceDate: refDate
        )

        try client.selectVehicle(car.id, referenceDate: refDate)
        _ = try client.createOdometerEntry(
            NewOdometerEntry(vehicleId: car.id, date: "2026-04-01", odometer: 41_200, notes: nil),
            referenceDate: refDate
        )
        _ = try client.createServiceRecord(
            NewServiceRecord(
                vehicleId: car.id,
                date: "2026-04-02",
                odometer: 41_200,
                description: "Tire Rotation",
                costCents: 4_500,
                category: "Maintenance",
                notes: nil,
                kind: .service
            ),
            referenceDate: refDate
        )
        _ = try client.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-04-05",
                odometer: 41_500,
                fuelMilliunits: 11_000,
                costCents: 4_180,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: refDate
        )
        _ = try client.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: car.id,
                name: "Engine Oil",
                intervalOdometer: 5_000,
                intervalDays: 180,
                lastCompletedDate: "2026-01-01",
                lastCompletedOdometer: 37_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .miles
            ),
            referenceDate: refDate
        )
        _ = try client.createModification(
            NewModification(
                vehicleId: car.id,
                partName: "Skid Plate",
                brand: "Primitive Racing",
                category: "Exterior",
                installDate: "2026-04-03",
                installOdometer: 41_300,
                costCents: 32_000,
                notes: nil,
                maintenanceRuleId: nil
            ),
            referenceDate: refDate
        )

        let bootstrap = try client.database.getAppSnapshotAsOf(
            activeVehicleId: car.id,
            referenceDate: refDate
        )
        XCTAssertEqual(bootstrap.vehicles.count, 2)
        let active = try XCTUnwrap(bootstrap.activeSnapshot)
        XCTAssertEqual(active.vehicle, car)
        XCTAssertEqual(active.currentOdometer, 41_500)
        XCTAssertEqual(active.maintenanceStatuses.count, 1)
        XCTAssertEqual(active.maintenanceStatuses.first?.status, .dueSoon)
        XCTAssertEqual(active.fuelEntries.count, 1)
        XCTAssertEqual(active.serviceRecords.count, 1)
        XCTAssertEqual(active.odometerEntries.count, 1)
        XCTAssertEqual(active.modifications.count, 1)
        XCTAssertEqual(active.fuelStats, client.fuelEconomyStats)
        XCTAssertEqual(active.buildCostSummary, client.buildCostSummary)
        XCTAssertEqual(client.bootstrapSnapshot, bootstrap)
        XCTAssertEqual(try client.currentBootstrapSnapshot(referenceDate: refDate), bootstrap)

        let mowerSnapshot = try client.database.getVehicleSnapshotAsOf(
            vehicleId: mower.id,
            referenceDate: refDate
        )
        XCTAssertEqual(mowerSnapshot.vehicle, mower)
        XCTAssertNil(mowerSnapshot.currentOdometer)
        XCTAssertTrue(mowerSnapshot.fuelEntries.isEmpty)
        XCTAssertTrue(mowerSnapshot.serviceRecords.isEmpty)
        XCTAssertTrue(mowerSnapshot.odometerEntries.isEmpty)
        XCTAssertTrue(mowerSnapshot.modifications.isEmpty)
        XCTAssertEqual(mowerSnapshot.buildCostSummary, BuildCostSummary(totalCostCents: 0, modCount: 0, byCategory: []))

        XCTAssertThrowsError(
            try client.database.getVehicleSnapshotAsOf(vehicleId: 99_999, referenceDate: refDate)
        ) { error in
            XCTAssertEqual(error as? FfiError, .NotFound(entity: "Vehicle", id: 99_999))
        }
    }

    func testBackgroundWorkerAsyncMutationsAndSnapshots() async throws {
        let refDate = "2026-05-01"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)

        let initial = try await worker.loadBootstrapPayload(referenceDate: refDate)
        XCTAssertTrue(initial.snapshot.vehicles.isEmpty)
        XCTAssertNil(initial.snapshot.activeSnapshot)
        XCTAssertEqual(initial.pragmaStatus?.userVersion, 9)

        let setup = try await worker.createVehicleWithOnboardingSetup(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#2563EB"
            ),
            initialOdometer: 12_000,
            anchorDate: refDate,
            baselineRules: [
                OnboardingBaselineRuleSeed(
                    title: "Engine Oil & Filter",
                    description: "Synthetic 0W-20",
                    intervalMiles: 5_000,
                    intervalDays: 180,
                    lastCompletedOdometer: nil,
                    lastCompletedDate: refDate,
                    notificationsEnabled: true,
                    countdownDisplay: .miles
                ),
            ]
        )
        let car = setup.value
        XCTAssertEqual(setup.snapshot.activeSnapshot?.vehicle.id, car.id)
        XCTAssertEqual(setup.snapshot.activeSnapshot?.currentOdometer, 12_000)
        XCTAssertEqual(setup.snapshot.activeSnapshot?.odometerEntries.count, 1)
        XCTAssertEqual(setup.snapshot.activeSnapshot?.maintenanceStatuses.count, 1)
        XCTAssertEqual(setup.currentEvaluations[car.id]?.first?.status, .ok)

        let dueSoonStep = try await worker.createOdometerEntry(
            NewOdometerEntry(vehicleId: car.id, date: "2026-05-10", odometer: 16_800, notes: nil),
            referenceDate: "2026-05-10"
        )
        XCTAssertEqual(dueSoonStep.previousEvaluations[car.id]?.first?.status, .ok)
        XCTAssertEqual(dueSoonStep.currentEvaluations[car.id]?.first?.status, .dueSoon)
        XCTAssertEqual(dueSoonStep.snapshot.activeSnapshot?.currentOdometer, 16_800)

        let overdueStep = try await worker.createFuelEntry(
            NewFuelEntry(
                vehicleId: car.id,
                date: "2026-05-12",
                odometer: 17_100,
                fuelMilliunits: 12_000,
                costCents: 4_500,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            referenceDate: "2026-05-12"
        )
        XCTAssertEqual(overdueStep.previousEvaluations[car.id]?.first?.status, .dueSoon)
        XCTAssertEqual(overdueStep.currentEvaluations[car.id]?.first?.status, .overdue)
        XCTAssertEqual(overdueStep.snapshot.activeSnapshot?.fuelEntries.count, 1)
        XCTAssertEqual(overdueStep.snapshot.activeSnapshot?.currentOdometer, 17_100)

        let rule = try XCTUnwrap(overdueStep.snapshot.activeSnapshot?.maintenanceStatuses.first?.rule)
        let completedStep = try await worker.completeMaintenanceRule(
            rule,
            date: "2026-05-15",
            odometer: 17_100,
            costCents: 9_500,
            notes: "Synthetic oil change",
            referenceDate: "2026-05-15"
        )
        XCTAssertEqual(completedStep.value.category, "Maintenance")
        XCTAssertEqual(completedStep.value.kind, .service)
        XCTAssertEqual(completedStep.snapshot.activeSnapshot?.serviceRecords.count, 1)
        XCTAssertEqual(completedStep.snapshot.activeSnapshot?.maintenanceStatuses.first?.status, .ok)
        XCTAssertEqual(completedStep.snapshot.activeSnapshot?.maintenanceStatuses.first?.odometerRemaining, 5_000)
        XCTAssertEqual(completedStep.snapshot.activeSnapshot?.maintenanceStatuses.first?.rule.countdownDisplay, .miles)

        let updatedServiceStep = try await worker.updateServiceRecord(
            id: completedStep.value.id,
            input: UpdateServiceRecord(
                date: "2026-05-15",
                odometer: 17_100,
                description: "Oil Pan Gasket Repair",
                costCents: 24_500,
                category: "Engine",
                notes: "Replaced leaking gasket",
                kind: .repair
            ),
            referenceDate: "2026-05-15"
        )
        XCTAssertEqual(updatedServiceStep.value.kind, .repair)
        XCTAssertEqual(updatedServiceStep.snapshot.activeSnapshot?.serviceRecords.first?.description, "Oil Pan Gasket Repair")

        let firstOdometerId = try XCTUnwrap(dueSoonStep.value.id as Int64?)
        let updatedOdometerStep = try await worker.updateOdometerEntry(
            id: firstOdometerId,
            input: UpdateOdometerEntry(date: "2026-05-10", odometer: 16_850, notes: "Corrected"),
            referenceDate: "2026-05-15"
        )
        XCTAssertEqual(updatedOdometerStep.value.odometer, 16_850)
        XCTAssertEqual(updatedOdometerStep.snapshot.activeSnapshot?.odometerEntries.first(where: { $0.id == firstOdometerId })?.odometer, 16_850)

        let secondVehicle = try await worker.createVehicle(
            NewVehicle(
                year: nil,
                make: "Honda",
                model: "EU2200i",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: "2026-05-15"
        ).value

        let selectedCarSnapshot = try await worker.selectVehicle(car.id, referenceDate: "2026-05-15")
        XCTAssertEqual(selectedCarSnapshot.activeSnapshot?.vehicle.id, car.id)
        XCTAssertEqual(selectedCarSnapshot.vehicles.count, 2)

        let zeroMileVehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2026,
                make: "Toyota",
                model: "GR86",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            initialOdometer: 0,
            includeEvaluations: false,
            referenceDate: "2026-05-15"
        )
        XCTAssertEqual(zeroMileVehicle.snapshot.activeSnapshot?.currentOdometer, 0)
        XCTAssertEqual(zeroMileVehicle.snapshot.activeSnapshot?.odometerEntries.first?.odometer, 0)
        _ = try await worker.deleteVehicle(id: zeroMileVehicle.value.id, referenceDate: "2026-05-15")

        // (c) End-to-end AddVehicleSetupForm simulation: parse "50,000", "0", and "",
        // seed vehicle + 3 enabled starter rules via createVehicleWithOnboardingSetup,
        // build PreparedVehicleState, and assert every mileage-based row renders both miles and days countdowns.
        XCTAssertEqual(Formatting.parseOdometer("50,000"), 50_000)
        XCTAssertEqual(Formatting.parseOdometer("0"), 0)
        XCTAssertNil(Formatting.parseOdometer("   "))

        let parsedInitialOdometer = try XCTUnwrap(Formatting.parseOdometer("50,000"))
        let onboardingSetup = try await worker.createVehicleWithOnboardingSetup(
            NewVehicle(
                year: 2024,
                make: "Subaru",
                model: "WRX",
                licensePlate: "ONBOARD-1",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            initialOdometer: parsedInitialOdometer,
            anchorDate: "2026-05-15",
            baselineRules: [
                OnboardingBaselineRuleSeed(
                    title: "Engine Oil & Filter",
                    description: "Engine oil and filter replacement",
                    intervalMiles: 5_000,
                    intervalDays: 180,
                    lastCompletedOdometer: nil,
                    lastCompletedDate: "2026-05-15",
                    notificationsEnabled: true,
                    countdownDisplay: .both
                ),
                OnboardingBaselineRuleSeed(
                    title: "Tire Rotation",
                    description: "Rotate tires and inspect tread depth",
                    intervalMiles: 6_000,
                    intervalDays: 180,
                    lastCompletedOdometer: nil,
                    lastCompletedDate: "2026-05-15",
                    notificationsEnabled: true,
                    countdownDisplay: .both
                ),
                OnboardingBaselineRuleSeed(
                    title: "Brake Fluid",
                    description: "Hydraulic brake fluid flush",
                    intervalMiles: 30_000,
                    intervalDays: 730,
                    lastCompletedOdometer: nil,
                    lastCompletedDate: "2026-05-15",
                    notificationsEnabled: true,
                    countdownDisplay: .both
                ),
            ]
        )
        let onboardingSnapshot = try XCTUnwrap(onboardingSetup.snapshot.activeSnapshot)
        let onboardingPrepared = try XCTUnwrap(onboardingSetup.preparedVehicleState)
        XCTAssertEqual(onboardingSnapshot.currentOdometer, 50_000)
        XCTAssertEqual(onboardingPrepared.currentOdometerText, "50,000 mi")
        XCTAssertEqual(onboardingPrepared.maintenanceRows.count, 3)
        XCTAssertEqual(onboardingPrepared.upcomingMaintenanceRows.count, 3)

        let expectedMilesCountdowns = [
            "Engine Oil & Filter": "5,000 mi left",
            "Tire Rotation": "6,000 mi left",
            "Brake Fluid": "30,000 mi left",
        ]
        let expectedDaysCountdowns = [
            "Engine Oil & Filter": "180d left",
            "Tire Rotation": "180d left",
            "Brake Fluid": "730d left",
        ]
        for row in onboardingPrepared.maintenanceRows {
            XCTAssertEqual(row.odometerCountdownText, expectedMilesCountdowns[row.title])
            XCTAssertEqual(row.daysCountdownText, expectedDaysCountdowns[row.title])
            XCTAssertNotNil(row.dueOdometerText)
            XCTAssertNotNil(row.dueDateText)
        }
        _ = try await worker.deleteVehicle(id: onboardingSetup.value.id, referenceDate: "2026-05-15")

        // (a) Creating a vehicle with an initial odometer and starter rules produces non-nil odometerRemaining immediately.
        let starterSetup = try await worker.createVehicleWithOnboardingSetup(
            NewVehicle(
                year: 2024,
                make: "Mazda",
                model: "3",
                licensePlate: "START-1",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            initialOdometer: 25_000,
            anchorDate: "2026-05-15",
            baselineRules: [
                OnboardingBaselineRuleSeed(
                    title: "Engine Oil & Filter",
                    description: "Starter rule",
                    intervalMiles: 5_000,
                    intervalDays: 180,
                    lastCompletedOdometer: nil,
                    lastCompletedDate: "2026-05-15",
                    notificationsEnabled: true,
                    countdownDisplay: .both
                ),
            ]
        )
        let starterEval = try XCTUnwrap(starterSetup.snapshot.activeSnapshot?.maintenanceStatuses.first)
        XCTAssertEqual(starterSetup.snapshot.activeSnapshot?.currentOdometer, 25_000)
        XCTAssertEqual(starterEval.rule.lastCompletedOdometer, 25_000)
        XCTAssertEqual(starterEval.odometerRemaining, 5_000)
        XCTAssertEqual(starterSetup.preparedVehicleState?.currentOdometerText, "25,000 mi")
        XCTAssertEqual(starterSetup.preparedVehicleState?.maintenanceRows.first?.odometerCountdownText, "5,000 mi left")
        _ = try await worker.deleteVehicle(id: starterSetup.value.id, referenceDate: "2026-05-15")

        // (b) Creating a mileage rule before any odometer, then logging two odometer readings,
        // anchors lastCompletedOdometer once and counts down odometerRemaining accurately.
        let deferredCar = try await worker.createVehicle(
            NewVehicle(
                year: 2023,
                make: "Honda",
                model: "Accord",
                licensePlate: "DEFER-1",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: "2026-05-15"
        ).value
        let deferredRuleStep = try await worker.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: deferredCar.id,
                name: "Tire Rotation",
                intervalOdometer: 6_000,
                intervalDays: nil,
                lastCompletedDate: nil,
                lastCompletedOdometer: nil,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .miles
            ),
            referenceDate: "2026-05-15"
        )
        XCTAssertNil(deferredRuleStep.value.lastCompletedOdometer)
        XCTAssertNil(deferredRuleStep.snapshot.activeSnapshot?.maintenanceStatuses.first?.odometerRemaining)
        XCTAssertNil(deferredRuleStep.preparedVehicleState?.currentOdometerText)
        XCTAssertEqual(deferredRuleStep.preparedVehicleState?.hasRulesAwaitingOdometer, true)
        XCTAssertEqual(deferredRuleStep.preparedVehicleState?.upcomingMaintenanceRows.first?.isAwaitingOdometer, true)

        let firstOdomStep = try await worker.createOdometerEntry(
            NewOdometerEntry(vehicleId: deferredCar.id, date: "2026-05-16", odometer: 10_000, notes: nil),
            referenceDate: "2026-05-16"
        )
        let evalAfterFirstOdom = try XCTUnwrap(firstOdomStep.snapshot.activeSnapshot?.maintenanceStatuses.first)
        XCTAssertEqual(evalAfterFirstOdom.rule.lastCompletedOdometer, 10_000)
        XCTAssertEqual(evalAfterFirstOdom.odometerRemaining, 6_000)
        XCTAssertEqual(firstOdomStep.preparedVehicleState?.currentOdometerText, "10,000 mi")
        XCTAssertEqual(firstOdomStep.preparedVehicleState?.hasRulesAwaitingOdometer, false)
        XCTAssertEqual(firstOdomStep.preparedVehicleState?.upcomingMaintenanceRows.first?.isAwaitingOdometer, false)
        XCTAssertEqual(firstOdomStep.preparedVehicleState?.upcomingMaintenanceRows.first?.odometerCountdownText, "6,000 mi left")

        let secondOdomStep = try await worker.createOdometerEntry(
            NewOdometerEntry(vehicleId: deferredCar.id, date: "2026-06-01", odometer: 11_400, notes: nil),
            referenceDate: "2026-06-01"
        )
        let evalAfterSecondOdom = try XCTUnwrap(secondOdomStep.snapshot.activeSnapshot?.maintenanceStatuses.first)
        XCTAssertEqual(evalAfterSecondOdom.rule.lastCompletedOdometer, 10_000)
        XCTAssertEqual(evalAfterSecondOdom.odometerRemaining, 4_600)
        XCTAssertEqual(secondOdomStep.preparedVehicleState?.currentOdometerText, "11,400 mi")
        XCTAssertEqual(secondOdomStep.preparedVehicleState?.upcomingMaintenanceRows.first?.odometerCountdownText, "4,600 mi left")

        _ = try await worker.deleteVehicle(id: deferredCar.id, referenceDate: "2026-06-01")
        _ = try await worker.deleteVehicle(id: secondVehicle.id, referenceDate: "2026-05-15")
        let afterDeletingAll = try await worker.deleteVehicle(id: car.id, referenceDate: "2026-05-15")
        XCTAssertTrue(afterDeletingAll.snapshot.vehicles.isEmpty)
        XCTAssertNil(afterDeletingAll.snapshot.activeSnapshot)
    }

    func testMeasureFiveHundredEntrySnapshotAcrossUniFfiPerformance() throws {
        let refDate = "2026-12-15"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)

        var fuelLines = ["Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes"]
        fuelLines.reserveCapacity(501)
        for index in 0..<500 {
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let year = 2022 + (index / 336)
            let odometer = 10_000 + index * 320
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            fuelLines.append("\(dateStr),\(odometer),12.500,43.75,true,false,Fill #\(index)")
        }

        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "Outback",
                licensePlate: "PERF-500",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )
        let summary = try client.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(fuelLines.joined(separator: "\n").utf8),
            kindOverride: .fuel,
            referenceDate: refDate
        )
        XCTAssertEqual(summary.importedCount, 500)

        var lastCount = 0
        measure {
            do {
                let snapshot = try client.database.getVehicleSnapshotAsOf(
                    vehicleId: car.id,
                    referenceDate: refDate
                )
                lastCount = snapshot.fuelEntries.count
            } catch {
                XCTFail("Snapshot load failed during benchmark: \(error)")
            }
        }
        XCTAssertEqual(lastCount, 500)
    }

    func testMeasureFormattingOneThousandCountdownsAndDisplayStringsPerformance() {
        let statuses: [MaintenanceStatus] = (0..<1_000).map { index in
            let display: CountdownDisplay
            switch index % 3 {
            case 0:
                display = .both
            case 1:
                display = .miles
            default:
                display = .days
            }
            let rule = MaintenanceRule(
                id: Int64(index + 1),
                vehicleId: 1,
                name: "Rule #\(index)",
                intervalOdometer: 5_000,
                intervalDays: 180,
                lastCompletedDate: "2026-06-01",
                lastCompletedOdometer: 40_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: display
            )
            return MaintenanceStatus(
                rule: rule,
                status: .ok,
                dueOdometer: 45_000,
                odometerRemaining: Int64(3_500 - (index % 4_000)),
                dueDate: "2026-11-28",
                daysRemaining: Int64(150 - (index % 200))
            )
        }

        var lastCharacterCount = 0
        measure {
            var charTotal = 0
            for index in statuses.indices {
                if let countdown = Formatting.maintenanceCountdown(statuses[index]) {
                    charTotal += countdown.count
                }
                charTotal += Formatting.cents(Int64((index + 1) * 1_234)).count
                charTotal += Formatting.odometer(Int64(45_000 + index)).count
            }
            lastCharacterCount = charTotal
        }
        XCTAssertGreaterThan(lastCharacterCount, 0)
    }

    func testMeasureBaselineThousandEntryFrameDataPrepPerformance() throws {
        let refDate = "2026-12-15"
        let client = try OpenDiffClient.openInMemory(referenceDate: refDate)

        let car = try client.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "Outback",
                licensePlate: "BENCH-1K",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            referenceDate: refDate
        )

        var fuelLines = ["Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes"]
        fuelLines.reserveCapacity(501)
        for index in 0..<500 {
            let year = 2022 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 10_000 + index * 320
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            fuelLines.append("\(dateStr),\(odometer),12.500,43.75,true,false,Fuel #\(index)")
        }
        let fuelSummary = try client.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(fuelLines.joined(separator: "\n").utf8),
            kindOverride: .fuel,
            referenceDate: refDate
        )
        XCTAssertEqual(fuelSummary.importedCount, 500)

        var serviceLines = ["Date,Odometer,Description,Cost,Category,Notes"]
        serviceLines.reserveCapacity(251)
        for index in 0..<250 {
            let year = 2022 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 12_000 + index * 500
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            serviceLines.append("\(dateStr),\(odometer),Service Item #\(index),89.50,Maintenance,Service Note #\(index)")
        }
        let serviceSummary = try client.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(serviceLines.joined(separator: "\n").utf8),
            kindOverride: .service,
            referenceDate: refDate
        )
        XCTAssertEqual(serviceSummary.importedCount, 250)

        var repairLines = ["Date,Odometer,Description,Cost,Category,Notes"]
        repairLines.reserveCapacity(101)
        for index in 0..<100 {
            let year = 2023 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 25_000 + index * 900
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            repairLines.append("\(dateStr),\(odometer),Repair Item #\(index),245.00,Powertrain,Repair Note #\(index)")
        }
        let repairSummary = try client.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(repairLines.joined(separator: "\n").utf8),
            kindOverride: .repair,
            referenceDate: refDate
        )
        XCTAssertEqual(repairSummary.importedCount, 100)

        var ruleIds: [Int64] = []
        ruleIds.reserveCapacity(25)
        for index in 0..<25 {
            let display: CountdownDisplay
            switch index % 3 {
            case 0:
                display = .both
            case 1:
                display = .miles
            default:
                display = .days
            }
            let baselineOdom = Int64(162_000 + (index * 300))
            let rule = try client.createMaintenanceRule(
                NewMaintenanceRule(
                    vehicleId: car.id,
                    name: "Baseline Rule #\(index)",
                    intervalOdometer: Int64(5_000 + (index * 250)),
                    intervalDays: Int64(180 + (index * 7)),
                    lastCompletedDate: "2026-06-01",
                    lastCompletedOdometer: baselineOdom,
                    notes: "Baseline interval rule #\(index)",
                    notificationsEnabled: index % 2 == 0,
                    countdownDisplay: display
                ),
                referenceDate: refDate
            )
            ruleIds.append(rule.id)
        }
        XCTAssertEqual(ruleIds.count, 25)

        let categories = ["Suspension", "Brakes", "Engine", "Interior", "Exterior"]
        var upgradeLines = ["Date,Odometer,Description,Brand,Category,Cost,Notes"]
        upgradeLines.reserveCapacity(101)
        for index in 0..<100 {
            let year = 2024 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 40_000 + index * 700
            let category = categories[index % categories.count]
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            upgradeLines.append("\(dateStr),\(odometer),Mod Part #\(index),OpenDiff Racing,\(category),349.99,Mod Note #\(index)")
        }
        let upgradeSummary = try client.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(upgradeLines.joined(separator: "\n").utf8),
            kindOverride: .upgrade,
            referenceDate: refDate
        )
        XCTAssertEqual(upgradeSummary.importedCount, 100)

        for index in 0..<25 {
            let month = (index % 12) + 1
            let day = (index % 28) + 1
            let dateStr = String(format: "2026-%02d-%02d", month, day)
            _ = try client.createModification(
                NewModification(
                    vehicleId: car.id,
                    partName: "Linked Mod #\(index)",
                    brand: "OpenDiff Pro",
                    category: categories[index % categories.count],
                    installDate: dateStr,
                    installOdometer: Int64(150_000 + index * 400),
                    costCents: Int64(45_000 + index * 1_500),
                    notes: "Linked mod note #\(index)",
                    maintenanceRuleId: ruleIds[index]
                ),
                referenceDate: refDate
            )
        }

        var measuredItemCount = 0
        var measuredCharCount = 0
        measure {
            do {
                let snapshot = try client.database.getVehicleSnapshotAsOf(
                    vehicleId: car.id,
                    referenceDate: refDate
                )

                var charTotal = 0
                charTotal += Formatting.vehicleTitle(snapshot.vehicle).count
                if let currentOdom = snapshot.currentOdometer {
                    charTotal += Formatting.odometer(currentOdom).count
                }

                // 1. MaintenanceView baseline prep (25 rules): group due vs upcoming & format countdowns
                var dueStatuses: [MaintenanceEvaluation] = []
                var upcomingStatuses: [MaintenanceEvaluation] = []
                for evaluation in snapshot.maintenanceStatuses {
                    switch evaluation.status {
                    case .overdue, .dueSoon:
                        dueStatuses.append(evaluation)
                    case .ok, .unknown:
                        upcomingStatuses.append(evaluation)
                    }
                    let metrics = Formatting.visibleCountdownMetrics(for: evaluation)
                    if let odomRemaining = metrics.odometerRemaining {
                        charTotal += Formatting.maintenanceOdometerCountdown(odomRemaining).count
                    }
                    if let daysRemaining = metrics.daysRemaining {
                        charTotal += Formatting.maintenanceDaysCountdown(daysRemaining).count
                    }
                    if let dueOdometer = evaluation.dueOdometer {
                        charTotal += Formatting.odometer(dueOdometer).count
                    }
                }

                // 2. LogsView baseline prep (350 records): filter, sort, & format rows
                let filteredServiceOnly = snapshot.serviceRecords.filter { $0.kind == .service }
                let filteredRepairsOnly = snapshot.serviceRecords.filter { $0.kind == .repair }
                let reverseChronologicalLogs = snapshot.serviceRecords.sorted {
                    ($0.date, $0.id) > ($1.date, $1.id)
                }
                for record in reverseChronologicalLogs {
                    charTotal += Formatting.cents(record.costCents).count
                    charTotal += Formatting.serviceKindTitle(record.kind).count
                    charTotal += Formatting.odometer(record.odometer).count
                }

                // 3. FuelView baseline prep (500 entries + segments): reverse segments & format rows
                let reversedSegments = Array(snapshot.fuelStats.segments.reversed())
                if let overall = snapshot.fuelStats.overallEconomyHundredths {
                    charTotal += Formatting.economyHundredths(overall).count
                }
                charTotal += Formatting.milliunits(snapshot.fuelStats.totalFuelMilliunits).count
                charTotal += Formatting.odometer(snapshot.fuelStats.trackedDistance).count
                charTotal += Formatting.cents(snapshot.fuelStats.totalCostCents).count
                for segment in reversedSegments {
                    if let segmentMpg = segment.economyHundredths {
                        charTotal += Formatting.economyHundredths(segmentMpg).count
                    }
                    charTotal += Formatting.odometer(segment.distance).count
                    charTotal += Formatting.milliunits(segment.fuelMilliunits).count
                    charTotal += Formatting.cents(segment.costCents).count
                }
                for entry in snapshot.fuelEntries {
                    charTotal += Formatting.cents(entry.costCents).count
                    if let odometer = entry.odometer {
                        charTotal += Formatting.odometer(odometer).count
                    }
                    charTotal += Formatting.milliunits(entry.fuelMilliunits).count
                    if let unitPriceDisplay = Formatting.effectiveUnitPriceDisplay(
                        totalCostCents: entry.costCents,
                        volumeMilliunits: entry.fuelMilliunits
                    ) {
                        charTotal += unitPriceDisplay.count
                    }
                }

                // 4. ModsView baseline prep (125 modifications): category filter, O(M*R) rule scan, & format rows
                let filteredMods = snapshot.modifications.filter { $0.category == "Suspension" }
                for item in snapshot.buildCostSummary.byCategory {
                    charTotal += Formatting.cents(item.totalCostCents).count
                }
                for mod in snapshot.modifications {
                    if let ruleId = mod.maintenanceRuleId,
                       let linked = snapshot.maintenanceStatuses.first(where: { $0.rule.id == ruleId }) {
                        charTotal += linked.rule.name.count
                    }
                    charTotal += Formatting.cents(mod.costCents).count
                    if let installOdom = mod.installOdometer {
                        charTotal += Formatting.odometer(installOdom).count
                    }
                }

                measuredItemCount =
                    dueStatuses.count
                    + upcomingStatuses.count
                    + reverseChronologicalLogs.count
                    + snapshot.fuelEntries.count
                    + snapshot.modifications.count
                    + (filteredServiceOnly.count + filteredRepairsOnly.count + filteredMods.count - filteredServiceOnly.count - filteredRepairsOnly.count - filteredMods.count)
                measuredCharCount = charTotal
            } catch {
                XCTFail("Baseline 1,000-entry frame data prep benchmark failed: \(error)")
            }
        }

        XCTAssertEqual(measuredItemCount, 1_000)
        XCTAssertGreaterThan(measuredCharCount, 0)
    }

    func testMeasureOptimizedThousandEntryFrameDataPrepPerformance() async throws {
        let refDate = "2026-12-15"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)

        let car = try await worker.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Subaru",
                model: "Outback",
                licensePlate: "BENCH-1K",
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            ),
            includeEvaluations: false,
            referenceDate: refDate
        ).value

        var fuelLines = ["Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes"]
        fuelLines.reserveCapacity(501)
        for index in 0..<500 {
            let year = 2022 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 10_000 + index * 320
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            fuelLines.append("\(dateStr),\(odometer),12.500,43.75,true,false,Fuel #\(index)")
        }
        let fuelSummary = try await worker.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(fuelLines.joined(separator: "\n").utf8),
            kindOverride: .fuel,
            includeEvaluations: false,
            referenceDate: refDate
        ).value
        XCTAssertEqual(fuelSummary.importedCount, 500)

        var serviceLines = ["Date,Odometer,Description,Cost,Category,Notes"]
        serviceLines.reserveCapacity(251)
        for index in 0..<250 {
            let year = 2022 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 12_000 + index * 500
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            serviceLines.append("\(dateStr),\(odometer),Service Item #\(index),89.50,Maintenance,Service Note #\(index)")
        }
        let serviceSummary = try await worker.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(serviceLines.joined(separator: "\n").utf8),
            kindOverride: .service,
            includeEvaluations: false,
            referenceDate: refDate
        ).value
        XCTAssertEqual(serviceSummary.importedCount, 250)

        var repairLines = ["Date,Odometer,Description,Cost,Category,Notes"]
        repairLines.reserveCapacity(101)
        for index in 0..<100 {
            let year = 2023 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 25_000 + index * 900
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            repairLines.append("\(dateStr),\(odometer),Repair Item #\(index),245.00,Powertrain,Repair Note #\(index)")
        }
        let repairSummary = try await worker.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(repairLines.joined(separator: "\n").utf8),
            kindOverride: .repair,
            includeEvaluations: false,
            referenceDate: refDate
        ).value
        XCTAssertEqual(repairSummary.importedCount, 100)

        var ruleIds: [Int64] = []
        ruleIds.reserveCapacity(25)
        for index in 0..<25 {
            let display: CountdownDisplay
            switch index % 3 {
            case 0:
                display = .both
            case 1:
                display = .miles
            default:
                display = .days
            }
            let baselineOdom = Int64(162_000 + (index * 300))
            let rule = try await worker.createMaintenanceRule(
                NewMaintenanceRule(
                    vehicleId: car.id,
                    name: "Baseline Rule #\(index)",
                    intervalOdometer: Int64(5_000 + (index * 250)),
                    intervalDays: Int64(180 + (index * 7)),
                    lastCompletedDate: "2026-06-01",
                    lastCompletedOdometer: baselineOdom,
                    notes: "Baseline interval rule #\(index)",
                    notificationsEnabled: index % 2 == 0,
                    countdownDisplay: display
                ),
                includeEvaluations: false,
                referenceDate: refDate
            ).value
            ruleIds.append(rule.id)
        }
        XCTAssertEqual(ruleIds.count, 25)

        let categories = ["Suspension", "Brakes", "Engine", "Interior", "Exterior"]
        var upgradeLines = ["Date,Odometer,Description,Brand,Category,Cost,Notes"]
        upgradeLines.reserveCapacity(101)
        for index in 0..<100 {
            let year = 2024 + (index / 336)
            let month = ((index % 336) / 28) + 1
            let day = (index % 28) + 1
            let odometer = 40_000 + index * 700
            let category = categories[index % categories.count]
            let dateStr = String(format: "%04d-%02d-%02d", year, month, day)
            upgradeLines.append("\(dateStr),\(odometer),Mod Part #\(index),OpenDiff Racing,\(category),349.99,Mod Note #\(index)")
        }
        let upgradeSummary = try await worker.importLubeLoggerCsv(
            vehicleId: car.id,
            csvData: Data(upgradeLines.joined(separator: "\n").utf8),
            kindOverride: .upgrade,
            includeEvaluations: false,
            referenceDate: refDate
        ).value
        XCTAssertEqual(upgradeSummary.importedCount, 100)

        for index in 0..<25 {
            let month = (index % 12) + 1
            let day = (index % 28) + 1
            let dateStr = String(format: "2026-%02d-%02d", month, day)
            _ = try await worker.createModification(
                NewModification(
                    vehicleId: car.id,
                    partName: "Linked Mod #\(index)",
                    brand: "OpenDiff Pro",
                    category: categories[index % categories.count],
                    installDate: dateStr,
                    installOdometer: Int64(150_000 + index * 400),
                    costCents: Int64(45_000 + index * 1_500),
                    notes: "Linked mod note #\(index)",
                    maintenanceRuleId: ruleIds[index]
                ),
                includeEvaluations: false,
                referenceDate: refDate
            )
        }

        // Snapshot load and PreparedVehicleState construction run once off @MainActor inside OpenDiffBackgroundWorker.
        let payload = try await worker.loadBootstrapPayload(
            includeEvaluations: false,
            referenceDate: refDate
        )
        let prepared = try XCTUnwrap(payload.preparedVehicleState)
        let garageVehicles = payload.preparedGarageVehicles

        XCTAssertEqual(garageVehicles.count, 1)
        XCTAssertEqual(prepared.dueMaintenanceRows.count + prepared.upcomingMaintenanceRows.count, 25)
        XCTAssertEqual(prepared.serviceRows.count, 350)
        XCTAssertEqual(prepared.serviceOnlyRows.count, 250)
        XCTAssertEqual(prepared.repairOnlyRows.count, 100)
        XCTAssertEqual(prepared.fuelRows.count, 500)
        XCTAssertEqual(prepared.fuelRows.first?.unitPriceText, "$3.500 /gal")
        XCTAssertEqual(prepared.modRows.count, 125)
        XCTAssertEqual(prepared.modRowsByCategory["Suspension"]?.count, 25)
        XCTAssertNotNil(prepared.modRows.first(where: { $0.linkedRuleId != nil })?.linkedRuleName)

        var measuredItemCount = 0
        var measuredCharCount = 0
        measure {
            var charTotal = prepared.vehicleTitle.count + (prepared.currentOdometerText?.count ?? 0)

            // 1. MaintenanceView (@MainActor reads pre-grouped rows directly)
            for row in prepared.dueMaintenanceRows {
                charTotal += row.title.count
                charTotal += row.statusLabel.count
                charTotal += row.odometerCountdownText?.count ?? 0
                charTotal += row.daysCountdownText?.count ?? 0
                charTotal += row.dueOdometerText?.count ?? 0
            }
            for row in prepared.upcomingMaintenanceRows {
                charTotal += row.title.count
                charTotal += row.statusLabel.count
                charTotal += row.odometerCountdownText?.count ?? 0
                charTotal += row.daysCountdownText?.count ?? 0
                charTotal += row.dueOdometerText?.count ?? 0
            }

            // 2. LogsView (@MainActor reads pre-filtered, pre-sorted rows directly)
            let filteredServiceOnly = prepared.serviceOnlyRows
            let filteredRepairsOnly = prepared.repairOnlyRows
            for row in prepared.serviceRows {
                charTotal += row.costText.count
                charTotal += row.metadataDateText.count
                charTotal += row.odometerText.count
            }

            // 3. FuelView (@MainActor reads pre-reversed segments & precomputed unit prices without FFI calls)
            charTotal += prepared.overallEconomyText.count
            charTotal += prepared.totalFuelText.count
            charTotal += prepared.trackedDistanceText.count
            charTotal += prepared.totalFuelCostText.count
            for segment in prepared.fuelSegmentRows {
                charTotal += segment.economyText.count
                charTotal += segment.distanceText.count
                charTotal += segment.volumeText.count
                charTotal += segment.costText.count
            }
            for row in prepared.fuelRows {
                charTotal += row.costText.count
                charTotal += row.odometerText?.count ?? 0
                charTotal += row.volumeText.count
                charTotal += row.unitPriceText?.count ?? 0
            }

            // 4. ModsView (@MainActor reads O(1) category dictionary & pre-resolved rule status badges)
            let filteredMods = prepared.modRowsByCategory["Suspension"] ?? []
            for item in prepared.buildCategoryRows {
                charTotal += item.totalCostText.count
            }
            for row in prepared.modRows {
                charTotal += row.linkedRuleName?.count ?? 0
                charTotal += row.costText.count
                charTotal += row.installOdometerText?.count ?? 0
            }

            for vehicleRow in garageVehicles {
                charTotal += vehicleRow.title.count + vehicleRow.subtitle.count
            }

            measuredItemCount =
                prepared.dueMaintenanceRows.count
                + prepared.upcomingMaintenanceRows.count
                + prepared.serviceRows.count
                + prepared.fuelRows.count
                + prepared.modRows.count
                + (filteredServiceOnly.count + filteredRepairsOnly.count + filteredMods.count - filteredServiceOnly.count - filteredRepairsOnly.count - filteredMods.count)
            measuredCharCount = charTotal
        }

        XCTAssertEqual(measuredItemCount, 1_000)
        XCTAssertGreaterThan(measuredCharCount, 0)
    }

    func testPreparedFuelAnalyticsComputesFullTankRangesPricePointsAndMonthlySpend() async throws {
        let refDate = "2026-12-15"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)
        let vehicleResult = try await worker.createVehicle(
            NewVehicle(
                year: 2024,
                make: "Subaru",
                model: "WRX",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "car",
                colorHex: "#2563EB"
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        let vehicle = vehicleResult.value

        // Fill-ups spanning > 1 year plus a trailing partial tank that must not emit a full-tank segment.
        let fillInputs: [(date: String, odometer: Int64, fuelMilli: Int64, costCents: Int64, full: Bool)] = [
            ("2025-10-10", 10_000, 10_000, 3_000, true),   // baseline (All only for price/spend)
            ("2026-02-15", 10_300, 10_000, 3_200, true),   // 30.00 MPG (1Y, All)
            ("2026-07-10", 10_600, 10_000, 3_400, true),   // 30.00 MPG (6M, 1Y, All)
            ("2026-10-05", 10_950, 10_000, 3_600, true),   // 35.00 MPG (3M, 6M, 1Y, All)
            ("2026-11-12", 11_200, 10_000, 3_800, true),   // 25.00 MPG (3M, 6M, 1Y, All)
            ("2026-12-01", 11_300, 5_000, 2_000, false),   // partial tank (unitPrice & monthlySpend only)
        ]

        var lastPrepared: PreparedVehicleState?
        for fill in fillInputs {
            let result = try await worker.createFuelEntry(
                NewFuelEntry(
                    vehicleId: vehicle.id,
                    date: fill.date,
                    odometer: fill.odometer,
                    fuelMilliunits: fill.fuelMilli,
                    costCents: fill.costCents,
                    isFullTank: fill.full,
                    missedFillUp: false,
                    notes: nil
                ),
                includeEvaluations: false,
                referenceDate: refDate
            )
            lastPrepared = result.preparedVehicleState
        }

        let analytics = try XCTUnwrap(lastPrepared?.fuelAnalytics)
        XCTAssertTrue(analytics.hasAnyFuelEntries)
        XCTAssertEqual(analytics.unitPricePoints.count, 6)
        XCTAssertEqual(analytics.monthlySpend.count, 6)
        XCTAssertEqual(analytics.totalSpendText, "$190.00")

        // All range: 4 full-tank segments (baseline + partial tank excluded from segment curve).
        let allSlice = analytics.slice(for: .all)
        XCTAssertTrue(allSlice.hasEnoughEconomyData)
        XCTAssertEqual(allSlice.points.map(\.isoDate), ["2026-02-15", "2026-07-10", "2026-10-05", "2026-11-12"])
        XCTAssertEqual(allSlice.points.map(\.economy), [30.0, 30.0, 35.0, 25.0])
        XCTAssertEqual(allSlice.averageEconomyText, "30.00 MPG")

        // 1Y (>= 2025-12-15): excludes 2025-10-10 entry from unit prices and monthly spend.
        let oneYearSlice = analytics.slice(for: .oneYear)
        XCTAssertEqual(oneYearSlice.points.count, 4)
        XCTAssertEqual(oneYearSlice.unitPricePoints.count, 5)
        XCTAssertEqual(oneYearSlice.monthlySpend.count, 5)
        XCTAssertEqual(oneYearSlice.totalSpendText, "$160.00")

        // 6M (>= 2026-06-15): includes Jul, Oct, Nov, Dec entries; 3 full-tank economy points.
        let sixMonthSlice = analytics.slice(for: .sixMonths)
        XCTAssertEqual(sixMonthSlice.points.map(\.isoDate), ["2026-07-10", "2026-10-05", "2026-11-12"])
        XCTAssertEqual(sixMonthSlice.unitPricePoints.count, 4)
        XCTAssertEqual(sixMonthSlice.monthlySpend.count, 4)
        XCTAssertEqual(sixMonthSlice.totalSpendText, "$128.00")

        // 3M (>= 2026-09-15): includes Oct, Nov, Dec entries; 2 full-tank economy points + partial Dec price/spend.
        let threeMonthSlice = analytics.slice(for: .threeMonths)
        XCTAssertTrue(threeMonthSlice.hasEnoughEconomyData)
        XCTAssertEqual(threeMonthSlice.points.map(\.isoDate), ["2026-10-05", "2026-11-12"])
        XCTAssertEqual(threeMonthSlice.averageEconomyText, "30.00 MPG")
        XCTAssertEqual(threeMonthSlice.unitPricePoints.map(\.isoDate), ["2026-10-05", "2026-11-12", "2026-12-01"])
        XCTAssertEqual(threeMonthSlice.unitPricePoints.last?.priceText, "$4.000 /gal")
        XCTAssertEqual(threeMonthSlice.averageUnitPriceText, "$3.760 /gal")
        XCTAssertEqual(threeMonthSlice.monthlySpend.map(\.monthKey), ["2026-10", "2026-11", "2026-12"])
        XCTAssertEqual(threeMonthSlice.totalSpendText, "$94.00")
    }

    func testPreparedVehicleAnalyticsComputesOwnershipCostModCategoriesAndMonthlyActivity() async throws {
        let refDate = "2026-12-15"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)
        let vehicleResult = try await worker.createVehicle(
            NewVehicle(
                year: 2022,
                make: "Toyota",
                model: "GR86",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "car",
                colorHex: "#DC2626"
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        let vehicle = vehicleResult.value

        // 1. Seed initial baseline odometer + service record at identical mileage (0 tracked distance -> "—").
        let firstService = try await worker.createServiceRecord(
            NewServiceRecord(
                vehicleId: vehicle.id,
                date: "2026-11-01",
                odometer: 10_000,
                description: "Pre-purchase inspection",
                costCents: 5_000,
                category: "Inspection",
                notes: nil,
                kind: .service
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        let zeroDistanceAnalytics = try XCTUnwrap(firstService.preparedVehicleState?.vehicleAnalytics)
        XCTAssertEqual(zeroDistanceAnalytics.totalSpendCents, 5_000)
        XCTAssertEqual(zeroDistanceAnalytics.totalSpendText, "$50.00")
        XCTAssertEqual(zeroDistanceAnalytics.trackedDistance, 0)
        XCTAssertEqual(zeroDistanceAnalytics.costPerDistanceText, "—")

        // 2. Add fuel & service in Nov and two categorized modifications in Dec (+1,000 mi total span).
        _ = try await worker.createFuelEntry(
            NewFuelEntry(
                vehicleId: vehicle.id,
                date: "2026-11-15",
                odometer: 10_500,
                fuelMilliunits: 12_000,
                costCents: 4_000,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        _ = try await worker.createServiceRecord(
            NewServiceRecord(
                vehicleId: vehicle.id,
                date: "2026-11-20",
                odometer: 10_600,
                description: "Synthetic oil change",
                costCents: 10_000,
                category: "Maintenance",
                notes: nil,
                kind: .service
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        _ = try await worker.createModification(
            NewModification(
                vehicleId: vehicle.id,
                partName: "Track Pad Kit",
                brand: "Ferodo",
                category: "Brakes",
                installDate: "2026-12-03",
                installOdometer: nil,
                costCents: 10_000,
                notes: nil,
                maintenanceRuleId: nil
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        let finalResult = try await worker.createModification(
            NewModification(
                vehicleId: vehicle.id,
                partName: "Coilover Kit",
                brand: "Ohlins",
                category: "Suspension",
                installDate: "2026-12-10",
                installOdometer: 11_000,
                costCents: 30_000,
                notes: nil,
                maintenanceRuleId: nil
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )

        let analytics = try XCTUnwrap(finalResult.preparedVehicleState?.vehicleAnalytics)
        XCTAssertTrue(analytics.hasSpendData)
        // 4,000 fuel + 15,000 service + 40,000 mods = 59,000 cents ($590.00) over 1,000 mi -> $0.59 /mi.
        XCTAssertEqual(analytics.totalSpendCents, 59_000)
        XCTAssertEqual(analytics.totalSpendText, "$590.00")
        XCTAssertEqual(analytics.trackedDistance, 1_000)
        XCTAssertEqual(analytics.costPerDistanceText, "$0.59 /mi")
        XCTAssertEqual(
            analytics.categorySplitSummaryText,
            "Fuel $40.00 · Service $150.00 · Mods $400.00"
        )

        XCTAssertEqual(analytics.ownershipSlices.count, 3)
        XCTAssertEqual(analytics.ownershipSlices[0].category, .fuel)
        XCTAssertEqual(analytics.ownershipSlices[0].totalCents, 4_000)
        XCTAssertEqual(analytics.ownershipSlices[1].category, .service)
        XCTAssertEqual(analytics.ownershipSlices[1].totalCents, 15_000)
        XCTAssertEqual(analytics.ownershipSlices[2].category, .modifications)
        XCTAssertEqual(analytics.ownershipSlices[2].totalCents, 40_000)

        // Sorted descending by total spend: Suspension ($300) then Brakes ($100).
        XCTAssertEqual(analytics.modCategorySpend.map(\.category), ["Suspension", "Brakes"])
        XCTAssertEqual(analytics.modCategorySpend.map(\.totalCents), [30_000, 10_000])

        // Monthly activity chronologically across 2026-11 (+600 mi, $190) and 2026-12 (+400 mi, $400).
        XCTAssertEqual(analytics.monthlyActivity.map(\.monthKey), ["2026-11", "2026-12"])
        XCTAssertEqual(analytics.monthlyActivity.map(\.distanceDriven), [600, 400])
        XCTAssertEqual(analytics.monthlyActivity.map(\.totalSpendCents), [19_000, 40_000])
        XCTAssertEqual(analytics.monthlyActivity.map(\.formattedSpend), ["$190.00", "$400.00"])
    }

    func testPreparedGarageVehicleRowsIncludeAllVehicleOdometersAndNonBreakingMenuTitles() async throws {
        let refDate = "2026-12-15"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)

        // 1. Both odometer and license plate (trimmed)
        let bothVehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2006,
                make: "Nissan",
                model: "Altima",
                licensePlate: "  ABC-1234  ",
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#1C1C1E"
            ),
            initialOdometer: 264_685,
            includeEvaluations: false,
            referenceDate: refDate
        )

        // Single-vehicle garage: subtitleText never carries an "Active" prefix.
        let singleVehicleRows = bothVehicle.preparedGarageVehicles
        XCTAssertEqual(singleVehicleRows.count, 1)
        let singleAltimaRow = try XCTUnwrap(singleVehicleRows.first)
        XCTAssertTrue(singleAltimaRow.isSelected)
        XCTAssertEqual(singleAltimaRow.subtitleText, "264,685 mi · ABC-1234")

        // 2. Odometer only (whitespace-only license plate ignored), 22-char name <= 25 preserves non-breaking spaces
        let odometerOnlyVehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2026,
                make: "Toyota",
                model: "GR Corolla",
                licensePlate: "   \t  ",
                vin: nil,
                notes: nil,
                icon: "hatchback",
                colorHex: "#15803D"
            ),
            initialOdometer: 142_800,
            includeEvaluations: false,
            referenceDate: refDate
        )

        // 3. License plate only (no odometer), exact 25-char boundary ("2026 Toyota Corolla Apex1")
        let plateOnlyVehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2026,
                make: "Toyota",
                model: "Corolla Apex1",
                licensePlate: " TRACK-86 ",
                vin: nil,
                notes: nil,
                icon: "coupe",
                colorHex: "#DC2626"
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )

        // 4. Neither odometer nor license plate (active vehicle, 26-char name >= 26 wraps cleanly without NBSP)
        let neitherVehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2026,
                make: "Toyota",
                model: "GR Corolla XSE",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "tractor",
                colorHex: "#15803D"
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )

        let rows = neitherVehicle.preparedGarageVehicles
        XCTAssertEqual(rows.count, 4)

        let altimaRow = try XCTUnwrap(rows.first { $0.id == bothVehicle.value.id })
        XCTAssertFalse(altimaRow.isSelected)
        XCTAssertEqual(altimaRow.title, "2006 Nissan Altima")
        XCTAssertEqual(altimaRow.menuTitle, "2006\u{00A0}Nissan\u{00A0}Altima")
        XCTAssertEqual(altimaRow.odometerText, "264,685 mi")
        XCTAssertEqual(altimaRow.subtitleText, "264,685 mi · ABC-1234")

        let corollaRow = try XCTUnwrap(rows.first { $0.id == odometerOnlyVehicle.value.id })
        XCTAssertFalse(corollaRow.isSelected)
        XCTAssertEqual(corollaRow.title.count, 22)
        XCTAssertEqual(corollaRow.menuTitle, "2026\u{00A0}Toyota\u{00A0}GR\u{00A0}Corolla")
        XCTAssertEqual(corollaRow.odometerText, "142,800 mi")
        XCTAssertEqual(corollaRow.subtitleText, "142,800 mi")

        let boundaryRow = try XCTUnwrap(rows.first { $0.id == plateOnlyVehicle.value.id })
        XCTAssertFalse(boundaryRow.isSelected)
        XCTAssertEqual(boundaryRow.title.count, 25)
        XCTAssertEqual(boundaryRow.menuTitle, "2026\u{00A0}Toyota\u{00A0}Corolla\u{00A0}Apex1")
        XCTAssertNil(boundaryRow.odometerText)
        XCTAssertEqual(boundaryRow.subtitleText, "TRACK-86")

        let longRow = try XCTUnwrap(rows.first { $0.id == neitherVehicle.value.id })
        XCTAssertTrue(longRow.isSelected)
        XCTAssertEqual(longRow.title.count, 26)
        XCTAssertEqual(longRow.menuTitle, "2026 Toyota GR Corolla XSE")
        XCTAssertFalse(longRow.menuTitle.contains("\u{00A0}"))
        XCTAssertNil(longRow.odometerText)
        XCTAssertNil(longRow.subtitleText)

        // Switching selection in a multi-vehicle garage leaves subtitleText clean without an "Active" prefix.
        let selectedAltimaResult = try await worker.selectVehiclePrepared(
            bothVehicle.value.id,
            referenceDate: refDate
        )
        let activeAltimaRow = try XCTUnwrap(
            selectedAltimaResult.preparedGarageVehicles.first { $0.id == bothVehicle.value.id }
        )
        XCTAssertTrue(activeAltimaRow.isSelected)
        XCTAssertEqual(activeAltimaRow.subtitleText, "264,685 mi · ABC-1234")
    }

    func testBootstrapRestoresPreferredVehicleIdAndFallsBackGracefullyOnStaleOrEmptyId() async throws {
        let refDate = "2026-12-15"
        let tempDir = try makeTempDirectory()
        let dbPath = fileSystemPath(for: tempDir.appendingPathComponent("preferred-vehicle.sqlite"))

        // Empty database with stale saved ID must return nil selection without throwing.
        let emptyOpen = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: false,
            preferredVehicleId: 999_999,
            referenceDate: refDate
        )
        XCTAssertTrue(emptyOpen.payload.snapshot.vehicles.isEmpty)
        XCTAssertNil(emptyOpen.payload.snapshot.activeSnapshot)
        XCTAssertNil(emptyOpen.payload.preparedVehicleState)

        // Seed 3 vehicles with distinct odometer data on v2 and v3.
        let v1 = try await emptyOpen.worker.createVehicle(
            NewVehicle(
                year: 2020,
                make: "Honda",
                model: "Civic",
                licensePlate: "FIRST-1",
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#1C1C1E"
            ),
            initialOdometer: 45_000,
            includeEvaluations: false,
            referenceDate: refDate
        ).value

        let v2 = try await emptyOpen.worker.createVehicle(
            NewVehicle(
                year: 2006,
                make: "Nissan",
                model: "Altima",
                licensePlate: "SECOND-2",
                vin: nil,
                notes: nil,
                icon: "sedan",
                colorHex: "#2563EB"
            ),
            initialOdometer: 264_685,
            includeEvaluations: false,
            referenceDate: refDate
        ).value

        let v3 = try await emptyOpen.worker.createVehicle(
            NewVehicle(
                year: 2026,
                make: "Toyota",
                model: "GR Corolla",
                licensePlate: "THIRD-3",
                vin: nil,
                notes: nil,
                icon: "hatchback",
                colorHex: "#DC2626"
            ),
            initialOdometer: 1_250,
            includeEvaluations: false,
            referenceDate: refDate
        ).value

        // Cold launch with matching non-first preferredVehicleId restores v2 and its snapshot.
        let restoreV2 = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: false,
            preferredVehicleId: v2.id,
            referenceDate: refDate
        )
        XCTAssertEqual(restoreV2.payload.snapshot.activeSnapshot?.vehicle.id, v2.id)
        XCTAssertEqual(restoreV2.payload.preparedVehicleState?.vehicleId, v2.id)
        XCTAssertEqual(restoreV2.payload.preparedVehicleState?.currentOdometerText, "264,685 mi")
        XCTAssertEqual(
            restoreV2.payload.preparedGarageVehicles.first(where: { $0.isSelected })?.id,
            v2.id
        )

        // Cold launch with matching third vehicle restores v3.
        let restoreV3 = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: false,
            preferredVehicleId: v3.id,
            referenceDate: refDate
        )
        XCTAssertEqual(restoreV3.payload.snapshot.activeSnapshot?.vehicle.id, v3.id)
        XCTAssertEqual(restoreV3.payload.preparedVehicleState?.currentOdometerText, "1,250 mi")

        // Delete v2, then cold-launch with stale v2.id -> must fall back cleanly to first vehicle (v1).
        _ = try await restoreV3.worker.deleteVehicle(
            id: v2.id,
            includeEvaluations: false,
            referenceDate: refDate
        )
        let restoreStale = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: false,
            preferredVehicleId: v2.id,
            referenceDate: refDate
        )
        XCTAssertEqual(restoreStale.payload.snapshot.activeSnapshot?.vehicle.id, v1.id)
        XCTAssertEqual(restoreStale.payload.preparedVehicleState?.vehicleId, v1.id)
        XCTAssertEqual(restoreStale.payload.preparedVehicleState?.currentOdometerText, "45,000 mi")

        // Cold launch with nil preferredVehicleId selects the first vehicle.
        let restoreNil = try await OpenDiffBackgroundWorker.openBootstrap(
            path: dbPath,
            includeEvaluations: false,
            preferredVehicleId: nil,
            referenceDate: refDate
        )
        XCTAssertEqual(restoreNil.payload.snapshot.activeSnapshot?.vehicle.id, v1.id)
    }

    func testCalendarRecurrenceRulePreparedRowCompletionAndLeadTime() async throws {
        let refDate = "2026-05-01"
        let worker = try await OpenDiffBackgroundWorker.openInMemory(referenceDate: refDate)

        let vehicle = try await worker.createVehicle(
            NewVehicle(
                year: 2024,
                make: "Mazda",
                model: "MX-5",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "convertible",
                colorHex: "#DC2626"
            ),
            initialOdometer: 12_000,
            includeEvaluations: false,
            referenceDate: refDate
        ).value

        let biweeklyResult = try await worker.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: vehicle.id,
                name: "Biweekly Wash",
                intervalOdometer: nil,
                intervalDays: nil,
                lastCompletedDate: nil,
                lastCompletedOdometer: nil,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .days,
                calendarIntervalValue: 2,
                calendarIntervalUnit: .weeks,
                calendarAnchorDate: "2026-05-04",
                reminderLeadDays: 3
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )

        let biweeklyRow = try XCTUnwrap(
            biweeklyResult.preparedVehicleState?.maintenanceRows.first(where: { $0.id == biweeklyResult.value.id })
        )
        XCTAssertEqual(biweeklyRow.status, .dueSoon)
        XCTAssertEqual(biweeklyRow.daysCountdownText, "3d left")
        XCTAssertEqual(biweeklyRow.scheduleSummaryText, "Every 2 weeks")
        XCTAssertEqual(biweeklyRow.dueDateText, "Due May 4, 2026 · Every 2 weeks")
        XCTAssertEqual(biweeklyRow.reminderLeadDays, 3)

        let yearlyResult = try await worker.createMaintenanceRule(
            NewMaintenanceRule(
                vehicleId: vehicle.id,
                name: "Annual Registration",
                intervalOdometer: nil,
                intervalDays: nil,
                lastCompletedDate: nil,
                lastCompletedOdometer: nil,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .days,
                calendarIntervalValue: 1,
                calendarIntervalUnit: .years,
                calendarAnchorDate: "2027-01-01",
                reminderLeadDays: 30
            ),
            includeEvaluations: false,
            referenceDate: refDate
        )
        let yearlyRow = try XCTUnwrap(
            yearlyResult.preparedVehicleState?.maintenanceRows.first(where: { $0.id == yearlyResult.value.id })
        )
        XCTAssertEqual(yearlyRow.scheduleSummaryText, "Yearly on Jan 1")
        XCTAssertEqual(yearlyRow.dueDateText, "Due Jan 1, 2027 · Yearly")
        XCTAssertEqual(yearlyRow.reminderLeadDays, 30)

        // Late completion of biweekly Monday rule on Wednesday 2026-05-20 snaps to Monday 2026-06-01
        let completed = try await worker.completeMaintenanceRule(
            biweeklyResult.value,
            date: "2026-05-20",
            odometer: 12_450,
            costCents: 0,
            notes: "Hand wash",
            includeEvaluations: false,
            referenceDate: "2026-05-20"
        )
        let updatedEval = try XCTUnwrap(
            completed.snapshot.activeSnapshot?.maintenanceStatuses.first(where: { $0.rule.id == biweeklyResult.value.id })
        )
        XCTAssertEqual(updatedEval.rule.calendarAnchorDate, "2026-06-01")
        XCTAssertEqual(updatedEval.rule.calendarIntervalValue, 2)
        XCTAssertEqual(updatedEval.rule.calendarIntervalUnit, .weeks)
        XCTAssertEqual(updatedEval.rule.reminderLeadDays, 3)
        XCTAssertEqual(updatedEval.dueDate, "2026-06-01")
        XCTAssertEqual(updatedEval.daysRemaining, 12)
        XCTAssertEqual(updatedEval.status, .ok)
    }
}
