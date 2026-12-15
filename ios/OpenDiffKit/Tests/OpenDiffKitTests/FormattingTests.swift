import Foundation
import OpenDiffKit
import XCTest

final class FormattingTests: XCTestCase {
    func testVehicleTitleAndImportKindTitle() {
        let withYear = Vehicle(
            id: 1,
            year: 2021,
            make: "Subaru",
            model: "Outback",
            licensePlate: nil,
            vin: nil,
            notes: nil,
            icon: "suv",
            colorHex: "#15803D"
        )
        XCTAssertEqual(Formatting.vehicleTitle(withYear), "2021 Subaru Outback")

        let yearlessEquipment = Vehicle(
            id: 2,
            year: nil,
            make: "Honda",
            model: "HRX217",
            licensePlate: nil,
            vin: nil,
            notes: nil,
            icon: "push_mower",
            colorHex: "#DC2626"
        )
        XCTAssertEqual(Formatting.vehicleTitle(yearlessEquipment), "Honda HRX217")

        XCTAssertEqual(Formatting.importKindTitle(.service), "Service Records")
        XCTAssertEqual(Formatting.importKindTitle(.repair), "Repair Records")
        XCTAssertEqual(Formatting.serviceKindTitle(.service), "Service")
        XCTAssertEqual(Formatting.serviceKindTitle(.repair), "Repair")
        XCTAssertEqual(Formatting.importKindTitle(.odometer), "Odometer Logs")
        XCTAssertEqual(Formatting.importKindTitle(.fuel), "Fuel Entries")
        XCTAssertEqual(Formatting.importKindTitle(.rule), "Maintenance Rules")
        XCTAssertEqual(Formatting.importKindTitle(.upgrade), "Modifications / Upgrades")
    }

    func testDisplayFormattersCentsMilliunitsOdometerAndEconomy() {
        XCTAssertEqual(Formatting.cents(0), "$0.00")
        XCTAssertEqual(Formatting.cents(5), "$0.05")
        XCTAssertEqual(Formatting.cents(123_456), "$1,234.56")
        XCTAssertEqual(Formatting.cents(-4_209), "-$42.09")
        XCTAssertEqual(Formatting.cents(Int64.min), "-$92,233,720,368,547,758.08")

        XCTAssertEqual(Formatting.editableDollars(fromCents: 0), "0.00")
        XCTAssertEqual(Formatting.editableDollars(fromCents: 5), "0.05")
        XCTAssertEqual(Formatting.editableDollars(fromCents: 123_456), "1234.56")
        XCTAssertEqual(Formatting.editableDollars(fromCents: -4_209), "-42.09")

        XCTAssertEqual(Formatting.milliunits(0), "0.000")
        XCTAssertEqual(Formatting.milliunits(5), "0.005")
        XCTAssertEqual(Formatting.milliunits(13_450), "13.450")
        XCTAssertEqual(Formatting.milliunits(-1_205), "-1.205")

        XCTAssertEqual(Formatting.economyHundredths(0), "0.00")
        XCTAssertEqual(Formatting.economyHundredths(5), "0.05")
        XCTAssertEqual(Formatting.economyHundredths(2_850), "28.50")
        XCTAssertEqual(Formatting.economyHundredths(-105), "-1.05")

        XCTAssertEqual(Formatting.odometer(0), "0 mi")
        XCTAssertEqual(Formatting.odometer(44_700), "44,700 mi")
        XCTAssertEqual(Formatting.odometer(-250), "-250 mi")
        XCTAssertEqual(Formatting.odometer(Int64.min), "-9,223,372,036,854,775,808 mi")
        XCTAssertEqual(Formatting.odometerMagnitude(-250), "250 mi")
        XCTAssertEqual(Formatting.odometerMagnitude(250), "250 mi")
        XCTAssertEqual(Formatting.odometerMagnitude(Int64.min), "9,223,372,036,854,775,808 mi")
    }

    func testEffectiveUnitPriceMilliunitsIntegerHalfUp() {
        XCTAssertEqual(
            Formatting.effectiveUnitPriceMilliunits(totalCostCents: 4_874, volumeMilliunits: 12_500),
            3_899
        )
        XCTAssertEqual(
            Formatting.effectiveUnitPriceDisplay(totalCostCents: 4_874, volumeMilliunits: 12_500),
            "$3.899 /gal"
        )
        XCTAssertNil(Formatting.effectiveUnitPriceMilliunits(totalCostCents: 0, volumeMilliunits: 10_000))
        XCTAssertNil(Formatting.effectiveUnitPriceMilliunits(totalCostCents: 4_000, volumeMilliunits: 0))
        XCTAssertNil(Formatting.effectiveUnitPriceMilliunits(totalCostCents: -100, volumeMilliunits: 10_000))
    }

    func testParseCurrencyToCentsEdgeCasesAndPrecision() {
        XCTAssertEqual(Formatting.parseCurrencyToCents(""), 0)
        XCTAssertEqual(Formatting.parseCurrencyToCents("   \t\n "), 0)
        XCTAssertNil(Formatting.parseCurrencyCents(""))
        XCTAssertNil(Formatting.parseCurrencyCents("   \t\n "))
        XCTAssertEqual(Formatting.parseCurrencyCents(" $48.72 "), 4_872)
        XCTAssertEqual(Formatting.parseCurrencyToCents("0"), 0)
        XCTAssertEqual(Formatting.parseCurrencyToCents("$1,234.56"), 123_456)
        XCTAssertEqual(Formatting.parseCurrencyToCents(" +47.5 "), 4_750)
        XCTAssertEqual(Formatting.parseCurrencyToCents(".50"), 50)
        XCTAssertEqual(Formatting.parseCurrencyToCents("10."), 1_000)
        XCTAssertEqual(Formatting.parseCurrencyToCents("-12.34"), -1_234)
        XCTAssertEqual(Formatting.parseCurrencyToCents("-$0.05"), -5)
        XCTAssertEqual(Formatting.parseCurrencyToCents("12.344"), 1_234)
        XCTAssertEqual(Formatting.parseCurrencyToCents("12.345"), 1_235)
        XCTAssertEqual(Formatting.parseCurrencyToCents("9.995"), 1_000)

        XCTAssertNil(Formatting.parseCurrencyToCents("$"))
        XCTAssertNil(Formatting.parseCurrencyToCents(","))
        XCTAssertNil(Formatting.parseCurrencyToCents("-"))
        XCTAssertNil(Formatting.parseCurrencyToCents("+"))
        XCTAssertNil(Formatting.parseCurrencyToCents("."))
        XCTAssertNil(Formatting.parseCurrencyToCents("1.2.3"))
        XCTAssertNil(Formatting.parseCurrencyToCents("$12.34abc"))
        XCTAssertNil(Formatting.parseCurrencyToCents("999999999999999999.99"))
    }

    func testParseDecimalToMilliunitsEdgeCasesAndPrecision() {
        XCTAssertNil(Formatting.parseDecimalToMilliunits(""))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("   "))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("."))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("-"))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("12.34.5"))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("12.3x"))
        XCTAssertNil(Formatting.parseDecimalToMilliunits("99999999999999999.999"))

        XCTAssertEqual(Formatting.parseDecimalToMilliunits("0"), 0)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits("13.45"), 13_450)
        XCTAssertEqual(Formatting.parseMilliunits("$3.499"), 3_499)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits(".25"), 250)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits("10.0054"), 10_005)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits("10.0055"), 10_006)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits("9.9995"), 10_000)
        XCTAssertEqual(Formatting.parseDecimalToMilliunits("-2.5"), -2_500)
    }

    func testParseOdometerAndIsoDateEdgeCases() {
        XCTAssertEqual(Formatting.parseOdometer("0"), 0)
        XCTAssertEqual(Formatting.parseOdometer(" 44,700 "), 44_700)
        XCTAssertEqual(Formatting.parseOdometer("-5"), -5)
        XCTAssertNil(Formatting.parseOdometer(""))
        XCTAssertNil(Formatting.parseOdometer("   "))
        XCTAssertNil(Formatting.parseOdometer("12.5"))
        XCTAssertNil(Formatting.parseOdometer("45k"))

        XCTAssertEqual(Formatting.parseIsoDate("2026-03-15"), "2026-03-15")
        XCTAssertEqual(Formatting.parseIsoDate(" 2024-02-29 "), "2024-02-29")
        XCTAssertNil(Formatting.parseIsoDate("2025-02-29"))
        XCTAssertNil(Formatting.parseIsoDate("2026-13-01"))
        XCTAssertNil(Formatting.parseIsoDate("03/15/2026"))
        XCTAssertNil(Formatting.parseIsoDate("today"))
    }

    func testIsoDateBridgingRoundTripsAcrossTimezones() {
        let offsetsSeconds = [-8 * 3600, -5 * 3600, 0, 9 * 3600]
        let sampleDates = ["2024-02-29", "2026-01-01", "2026-03-08", "2026-11-01", "2026-12-31"]

        for offset in offsetsSeconds {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: offset) ?? TimeZone(secondsFromGMT: 0)!

            for iso in sampleDates {
                let parsedDate = Formatting.date(fromIsoDate: "  \(iso) ", calendar: calendar)
                XCTAssertNotNil(parsedDate, "Expected valid Date for \(iso)")
                if let parsedDate {
                    XCTAssertEqual(Formatting.isoDate(from: parsedDate, calendar: calendar), iso)
                }
            }

            XCTAssertNil(Formatting.date(fromIsoDate: "2025-02-29", calendar: calendar))
            XCTAssertNil(Formatting.date(fromIsoDate: "1899-12-31", calendar: calendar))
            XCTAssertNil(Formatting.date(fromIsoDate: "not-a-date", calendar: calendar))
            XCTAssertNil(Formatting.date(fromIsoDate: "", calendar: calendar))
        }
    }

    func testMaintenanceCountdownDisplayAndGracefulSingleIntervalFallback() {
        XCTAssertEqual(Formatting.countdownDisplayTitle(.both), "Both")
        XCTAssertEqual(Formatting.countdownDisplayTitle(.miles), "Miles")
        XCTAssertEqual(Formatting.countdownDisplayTitle(.days), "Days")

        func makeStatus(
            display: CountdownDisplay,
            odometerRemaining: Int64?,
            daysRemaining: Int64?
        ) -> MaintenanceStatus {
            let rule = MaintenanceRule(
                id: 1,
                vehicleId: 1,
                name: "Engine Oil & Filter",
                intervalOdometer: odometerRemaining == nil ? nil : 5_000,
                intervalDays: daysRemaining == nil ? nil : 180,
                lastCompletedDate: "2026-01-01",
                lastCompletedOdometer: 40_000,
                notes: nil,
                notificationsEnabled: true,
                countdownDisplay: display
            )
            return MaintenanceStatus(
                rule: rule,
                status: .ok,
                dueOdometer: odometerRemaining == nil ? nil : 45_000,
                odometerRemaining: odometerRemaining,
                dueDate: daysRemaining == nil ? nil : "2026-06-30",
                daysRemaining: daysRemaining
            )
        }

        let bothStatus = makeStatus(display: .both, odometerRemaining: 5_000, daysRemaining: 177)
        XCTAssertEqual(Formatting.maintenanceCountdown(bothStatus), "5,000 mi left · 177d left")
        XCTAssertEqual(
            Formatting.visibleCountdownMetrics(for: bothStatus),
            MaintenanceCountdownMetrics(odometerRemaining: 5_000, daysRemaining: 177)
        )

        let milesOnlyPref = makeStatus(display: .miles, odometerRemaining: 5_000, daysRemaining: 177)
        XCTAssertEqual(Formatting.maintenanceCountdown(milesOnlyPref), "5,000 mi left")
        XCTAssertEqual(
            Formatting.visibleCountdownMetrics(for: milesOnlyPref),
            MaintenanceCountdownMetrics(odometerRemaining: 5_000, daysRemaining: nil)
        )

        let daysOnlyPref = makeStatus(display: .days, odometerRemaining: 5_000, daysRemaining: 177)
        XCTAssertEqual(Formatting.maintenanceCountdown(daysOnlyPref), "177d left")
        XCTAssertEqual(
            Formatting.visibleCountdownMetrics(for: daysOnlyPref),
            MaintenanceCountdownMetrics(odometerRemaining: nil, daysRemaining: 177)
        )

        // Graceful fallback when preference disagrees with the only available interval
        let onlyMilesAvailableWithDaysPref = makeStatus(display: .days, odometerRemaining: 1_250, daysRemaining: nil)
        XCTAssertEqual(Formatting.maintenanceCountdown(onlyMilesAvailableWithDaysPref), "1,250 mi left")

        let onlyDaysAvailableWithMilesPref = makeStatus(display: .miles, odometerRemaining: nil, daysRemaining: 45)
        XCTAssertEqual(Formatting.maintenanceCountdown(onlyDaysAvailableWithMilesPref), "45d left")

        // Overdue formatting including Int64.min safety
        let overdueBoth = makeStatus(display: .both, odometerRemaining: -250, daysRemaining: -10)
        XCTAssertEqual(Formatting.maintenanceCountdown(overdueBoth), "Overdue by 250 mi · Overdue by 10d")

        let minIntDays = makeStatus(display: .days, odometerRemaining: nil, daysRemaining: Int64.min)
        XCTAssertEqual(
            Formatting.maintenanceCountdown(minIntDays),
            "Overdue by 9223372036854775808d"
        )

        // Unknown / no baseline
        let neither = makeStatus(display: .both, odometerRemaining: nil, daysRemaining: nil)
        XCTAssertNil(Formatting.maintenanceCountdown(neither))
        XCTAssertTrue(Formatting.visibleCountdownMetrics(for: neither).isEmpty)
    }

    func testShortDisplayDateUsesConciseCachedFormatter() {
        XCTAssertEqual(Formatting.shortDisplayDate(fromIsoDate: "2026-12-15"), "Dec 15, 2026")
        XCTAssertEqual(Formatting.shortDisplayDate(fromIsoDate: "2026-01-05"), "Jan 5, 2026")
        XCTAssertEqual(Formatting.shortDisplayDate(fromIsoDate: "not-a-date"), "not-a-date")
    }
}
