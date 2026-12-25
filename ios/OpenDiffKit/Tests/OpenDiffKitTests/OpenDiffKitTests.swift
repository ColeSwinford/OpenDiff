import Foundation
import XCTest
@testable import OpenDiffKit

final class OpenDiffKitTests: XCTestCase {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenDiffKitTests-\(UUID().uuidString)", isDirectory: true)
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

    private func assertNoWalSidecars(for dbURL: URL, file: StaticString = #filePath, line: UInt = #line) {
        let dbPath = fileSystemPath(for: dbURL)
        let walPath = dbPath + "-wal"
        let shmPath = dbPath + "-shm"
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: walPath),
            "Unexpected WAL sidecar at \(walPath)",
            file: file,
            line: line
        )
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: shmPath),
            "Unexpected SHM sidecar at \(shmPath)",
            file: file,
            line: line
        )
    }

    func testOnDiskPersistenceAndICloudSafePragmas() throws {
        let tempDir = try makeTempDirectory()
        let dbURL = tempDir.appendingPathComponent("opendiff.sqlite")
        let dbPath = fileSystemPath(for: dbURL)

        var carId: Int64 = 0
        do {
            let db = try OpenDiffDatabase.open(path: dbPath)
            let pragmas = try db.pragmaStatus()
            XCTAssertEqual(pragmas.journalMode.lowercased(), "delete")
            XCTAssertEqual(pragmas.synchronous, 2)
            XCTAssertTrue(pragmas.foreignKeys)
            XCTAssertEqual(pragmas.userVersion, currentSchemaVersion())
            XCTAssertEqual(try db.schemaVersion(), currentSchemaVersion())

            let car = try db.createVehicle(
                input: NewVehicle(
                    year: 2021,
                    make: "Subaru",
                    model: "Outback",
                    licensePlate: "ODF-101",
                    vin: "4S4BTANC0M3123456",
                    notes: "Daily driver",
                    icon: "suv",
                    colorHex: "#15803D"
                )
            )
            XCTAssertEqual(car.icon, "suv")
            XCTAssertEqual(car.colorHex, "#15803D")
            carId = car.id

            let mower = try db.createVehicle(
                input: NewVehicle(
                    year: nil,
                    make: "Honda",
                    model: "HRX217",
                    licensePlate: nil,
                    vin: nil,
                    notes: "Lawn mower",
                    icon: "push_mower",
                    colorHex: "#dc2626"
                )
            )
            XCTAssertNil(mower.year)
            XCTAssertEqual(mower.icon, "push_mower")
            XCTAssertEqual(mower.colorHex, "#DC2626")
            XCTAssertEqual(try db.listVehicles().count, 2)
            assertNoWalSidecars(for: dbURL)
        }

        let reopened = try OpenDiffDatabase.open(path: dbPath)
        let vehicles = try reopened.listVehicles()
        XCTAssertEqual(vehicles.count, 2)

        let updated = try reopened.updateVehicle(
            id: carId,
            input: UpdateVehicle(
                year: 2022,
                make: "Subaru",
                model: "Outback Wilderness",
                licensePlate: "ODF-202",
                vin: "4S4BTANC0M3123456",
                notes: nil,
                icon: "🏎️",
                colorHex: "#2563eb"
            )
        )
        XCTAssertEqual(updated.year, 2022)
        XCTAssertEqual(updated.model, "Outback Wilderness")
        XCTAssertEqual(updated.icon, "🏎️")
        XCTAssertEqual(updated.colorHex, "#2563EB")
        XCTAssertEqual(try reopened.getVehicle(id: carId), updated)

        try reopened.deleteVehicle(id: carId)
        XCTAssertEqual(try reopened.listVehicles().count, 1)
        assertNoWalSidecars(for: dbURL)
    }

    func testServiceAndFuelCrudWithFuelEconomyStats() throws {
        let tempDir = try makeTempDirectory()
        let dbURL = tempDir.appendingPathComponent("crud-fuel.sqlite")
        let db = try OpenDiffDatabase.open(path: fileSystemPath(for: dbURL))

        let car = try db.createVehicle(
            input: NewVehicle(
                year: 2020,
                make: "Mazda",
                model: "CX-5",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            )
        )

        // Service record CRUD
        let service = try db.createServiceRecord(
            input: NewServiceRecord(
                vehicleId: car.id,
                date: "2026-01-10",
                odometer: 10_000,
                description: "Oil & Filter",
                costCents: 7_500,
                category: "Maintenance",
                notes: nil,
                kind: .service
            )
        )
        XCTAssertEqual(service.kind, .service)
        let updatedService = try db.updateServiceRecord(
            id: service.id,
            input: UpdateServiceRecord(
                date: "2026-01-10",
                odometer: 10_000,
                description: "Full Synthetic Oil & Filter",
                costCents: 8_250,
                category: "Maintenance",
                notes: "0W-20",
                kind: .repair
            )
        )
        XCTAssertEqual(updatedService.kind, .repair)
        XCTAssertEqual(try db.getServiceRecord(id: service.id), updatedService)
        XCTAssertEqual(try db.listServiceRecords(vehicleId: car.id).count, 1)

        // Fuel entry CRUD + partial fill-up accumulation:
        // Baseline full tank at 10,000 -> partial (+5.000) -> full tank at 10,450 (+10.000)
        // Distance = 450, Fuel = 15.000 => 30.00 (3000 hundredths)
        _ = try db.createFuelEntry(
            input: NewFuelEntry(
                vehicleId: car.id,
                date: "2026-01-01",
                odometer: 10_000,
                fuelMilliunits: 12_000,
                costCents: 4_200,
                isFullTank: true,
                missedFillUp: false,
                notes: "Baseline"
            )
        )
        let partial = try db.createFuelEntry(
            input: NewFuelEntry(
                vehicleId: car.id,
                date: "2026-01-15",
                odometer: 10_150,
                fuelMilliunits: 5_000,
                costCents: 1_800,
                isFullTank: false,
                missedFillUp: false,
                notes: "Partial"
            )
        )
        let closingFull = try db.createFuelEntry(
            input: NewFuelEntry(
                vehicleId: car.id,
                date: "2026-02-01",
                odometer: 10_450,
                fuelMilliunits: 10_000,
                costCents: 3_600,
                isFullTank: true,
                missedFillUp: false,
                notes: nil
            )
        )

        let updatedClosing = try db.updateFuelEntry(
            id: closingFull.id,
            input: UpdateFuelEntry(
                date: "2026-02-01",
                odometer: 10_450,
                fuelMilliunits: 10_000,
                costCents: 3_650,
                isFullTank: true,
                missedFillUp: false,
                notes: "Top-tier station"
            )
        )
        XCTAssertEqual(try db.getFuelEntry(id: closingFull.id), updatedClosing)
        XCTAssertEqual(try db.listFuelEntries(vehicleId: car.id).count, 3)

        let stats = try db.fuelEconomyStats(vehicleId: car.id)
        XCTAssertEqual(stats.entryCount, 3)
        XCTAssertEqual(stats.totalFuelMilliunits, 27_000)
        XCTAssertEqual(stats.totalCostCents, 9_650)
        XCTAssertEqual(stats.trackedDistance, 450)
        XCTAssertEqual(stats.trackedFuelMilliunits, 15_000)
        XCTAssertEqual(stats.overallEconomyHundredths, 3_000)
        XCTAssertEqual(stats.segments.count, 1)
        XCTAssertEqual(stats.segments[0].fillCount, 2)
        XCTAssertEqual(stats.segments[0].economyHundredths, 3_000)

        try db.deleteFuelEntry(id: partial.id)
        try db.deleteServiceRecord(id: service.id)
        XCTAssertEqual(try db.listFuelEntries(vehicleId: car.id).count, 2)
        XCTAssertTrue(try db.listServiceRecords(vehicleId: car.id).isEmpty)
        assertNoWalSidecars(for: dbURL)
    }

    func testMaintenanceEvaluationAndCustomThresholds() throws {
        let db = try OpenDiffDatabase.openInMemory()
        let vehicle = try db.createVehicle(
            input: NewVehicle(
                year: 2019,
                make: "Honda",
                model: "Civic",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: OpenDiffClient.defaultVehicleIcon,
                colorHex: OpenDiffClient.defaultVehicleColorHex
            )
        )

        _ = try db.createOdometerEntry(
            input: NewOdometerEntry(
                vehicleId: vehicle.id,
                date: "2026-03-01",
                odometer: 44_700,
                notes: nil
            )
        )
        let rule = try db.createMaintenanceRule(
            input: NewMaintenanceRule(
                vehicleId: vehicle.id,
                name: "Oil Change",
                intervalOdometer: 5_000,
                intervalDays: 180,
                lastCompletedDate: "2026-01-01",
                lastCompletedOdometer: 40_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: .miles
            )
        )
        XCTAssertTrue(rule.notificationsEnabled)
        XCTAssertEqual(rule.countdownDisplay, .miles)

        XCTAssertEqual(try db.currentOdometer(vehicleId: vehicle.id), 44_700)

        let dueSoon = try db.evaluateMaintenance(
            vehicleId: vehicle.id,
            referenceDate: "2026-03-01",
            odometerOverride: nil
        )
        XCTAssertEqual(dueSoon.count, 1)
        XCTAssertEqual(dueSoon[0].status, .dueSoon)
        XCTAssertEqual(dueSoon[0].dueOdometer, 45_000)
        XCTAssertEqual(dueSoon[0].odometerRemaining, 300)
        XCTAssertEqual(dueSoon[0].dueDate, "2026-06-30")
        XCTAssertEqual(dueSoon[0].daysRemaining, 121)

        let overdue = try db.evaluateMaintenance(
            vehicleId: vehicle.id,
            referenceDate: "2026-03-01",
            odometerOverride: 45_200
        )
        XCTAssertEqual(overdue[0].status, .overdue)
        XCTAssertEqual(overdue[0].odometerRemaining, -200)

        let customOk = try db.evaluateMaintenanceWithThresholds(
            vehicleId: vehicle.id,
            referenceDate: "2026-03-01",
            odometerOverride: nil,
            thresholds: DueThresholds(odometerUnits: 200, days: 14)
        )
        XCTAssertEqual(customOk[0].status, .ok)
    }

    func testLubeLoggerCsvImportAndIdempotency() throws {
        let tempDir = try makeTempDirectory()
        let dbURL = tempDir.appendingPathComponent("import.sqlite")
        let csvURL = tempDir.appendingPathComponent("service.csv")

        let db = try OpenDiffDatabase.open(path: fileSystemPath(for: dbURL))
        let vehicle = try db.createVehicle(
            input: NewVehicle(
                year: 2023,
                make: "Ford",
                model: "Maverick",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "truck",
                colorHex: "#D97706"
            )
        )

        let serviceCsv = """
        Date,Odometer,Description,Cost,Notes
        01/15/2026,"41,250",Tire Rotation,$45.50,Front to back
        """
        try serviceCsv.write(to: csvURL, atomically: true, encoding: .utf8)

        let firstFileImport = try db.importLubeloggerCsvFile(
            vehicleId: vehicle.id,
            path: fileSystemPath(for: csvURL),
            kindOverride: nil
        )
        XCTAssertEqual(firstFileImport.kind, .service)
        XCTAssertEqual(firstFileImport.importedCount, 1)
        XCTAssertEqual(firstFileImport.skippedDuplicates, 0)

        let secondFileImport = try db.importLubeloggerCsvFile(
            vehicleId: vehicle.id,
            path: fileSystemPath(for: csvURL),
            kindOverride: nil
        )
        XCTAssertEqual(secondFileImport.kind, .service)
        XCTAssertEqual(secondFileImport.importedCount, 0)
        XCTAssertEqual(secondFileImport.skippedDuplicates, 1)

        let records = try db.listServiceRecords(vehicleId: vehicle.id)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records[0].date, "2026-01-15")
        XCTAssertEqual(records[0].odometer, 41_250)
        XCTAssertEqual(records[0].costCents, 4_550)

        let fuelCsv = """
        Date,Odometer,FuelConsumed,Cost,IsFillToFull,MissedFuelUp,Notes
        2/20/2026,42000,11.250,$38.90,True,False,Highway fill
        """
        let fuelImport = try db.importLubeloggerCsv(
            vehicleId: vehicle.id,
            csvData: Data(fuelCsv.utf8),
            kindOverride: .fuel
        )
        XCTAssertEqual(fuelImport.kind, .fuel)
        XCTAssertEqual(fuelImport.importedCount, 1)
        XCTAssertEqual(fuelImport.skippedDuplicates, 0)

        let fuelEntries = try db.listFuelEntries(vehicleId: vehicle.id)
        XCTAssertEqual(fuelEntries.count, 1)
        XCTAssertEqual(fuelEntries[0].date, "2026-02-20")
        XCTAssertEqual(fuelEntries[0].fuelMilliunits, 11_250)
        XCTAssertEqual(fuelEntries[0].costCents, 3_890)
        XCTAssertTrue(fuelEntries[0].isFullTank)
        XCTAssertFalse(fuelEntries[0].missedFillUp)
        assertNoWalSidecars(for: dbURL)
    }

    func testTypedFfiErrorsAndTopLevelHelpers() throws {
        XCTAssertEqual(currentSchemaVersion(), 9)
        XCTAssertEqual(defaultDueThresholds(), DueThresholds(odometerUnits: 500, days: 14))
        XCTAssertEqual(todayIsoDate().count, 10)

        let db = try OpenDiffDatabase.openInMemory()

        do {
            _ = try db.getVehicle(id: 999)
            XCTFail("Expected FfiError.NotFound")
        } catch let error as FfiError {
            XCTAssertEqual(error, .NotFound(entity: "Vehicle", id: 999))
        }

        do {
            _ = try db.createVehicle(
                input: NewVehicle(
                    year: 1800,
                    make: "Ford",
                    model: "Model A",
                    licensePlate: nil,
                    vin: nil,
                    notes: nil,
                    icon: OpenDiffClient.defaultVehicleIcon,
                    colorHex: OpenDiffClient.defaultVehicleColorHex
                )
            )
            XCTFail("Expected FfiError.Validation for year")
        } catch let error as FfiError {
            guard case let .Validation(field, _) = error else {
                XCTFail("Unexpected FfiError: \(error)")
                return
            }
            XCTAssertEqual(field, "year")
        }

        do {
            _ = try db.createVehicle(
                input: NewVehicle(
                    year: nil,
                    make: "Honda",
                    model: "EU2200i",
                    licensePlate: nil,
                    vin: nil,
                    notes: nil,
                    icon: "push_mower",
                    colorHex: "not-a-hex"
                )
            )
            XCTFail("Expected FfiError.Validation for color_hex")
        } catch let error as FfiError {
            guard case let .Validation(field, _) = error else {
                XCTFail("Unexpected FfiError: \(error)")
                return
            }
            XCTAssertEqual(field, "color_hex")
        }

        let equipment = try db.createVehicle(
            input: NewVehicle(
                year: nil,
                make: "Honda",
                model: "EU2200i",
                licensePlate: nil,
                vin: nil,
                notes: nil,
                icon: "🚜",
                colorHex: "#15803D"
            )
        )

        do {
            _ = try db.createServiceRecord(
                input: NewServiceRecord(
                    vehicleId: equipment.id,
                    date: "03/15/2026",
                    odometer: 100,
                    description: "Oil change",
                    costCents: 1_500,
                    category: nil,
                    notes: nil,
                    kind: .service
                )
            )
            XCTFail("Expected FfiError.InvalidDate")
        } catch let error as FfiError {
            XCTAssertEqual(error, .InvalidDate(value: "03/15/2026"))
        }

        do {
            _ = try db.createFuelEntry(
                input: NewFuelEntry(
                    vehicleId: equipment.id,
                    date: "2026-03-15",
                    odometer: 100,
                    fuelMilliunits: 1_000,
                    costCents: -50,
                    isFullTank: true,
                    missedFillUp: false,
                    notes: nil
                )
            )
            XCTFail("Expected FfiError.NegativeValue")
        } catch let error as FfiError {
            XCTAssertEqual(error, .NegativeValue(field: "cost_cents", value: -50))
        }

        do {
            let badCsv = "Date,Odometer,Notes\n2026-03-15,not-a-number,bad\n"
            _ = try db.importLubeloggerCsv(
                vehicleId: equipment.id,
                csvData: Data(badCsv.utf8),
                kindOverride: nil
            )
            XCTFail("Expected FfiError.CsvImport")
        } catch let error as FfiError {
            guard case let .CsvImport(row, _) = error else {
                XCTFail("Unexpected FfiError: \(error)")
                return
            }
            XCTAssertEqual(row, 2)
        }
    }
}
