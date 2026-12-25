import Foundation

public typealias MaintenanceStatus = MaintenanceEvaluation

public extension MaintenanceRule {
    var hasCalendarSchedule: Bool {
        calendarIntervalValue != nil && calendarIntervalUnit != nil && calendarAnchorDate != nil
    }
}

public extension CalendarIntervalUnit {
    static let allCases: [CalendarIntervalUnit] = [.days, .weeks, .months, .years]
}

public struct MaintenanceCountdownMetrics: Equatable, Sendable {
    public let odometerRemaining: Int64?
    public let daysRemaining: Int64?

    public init(odometerRemaining: Int64?, daysRemaining: Int64?) {
        self.odometerRemaining = odometerRemaining
        self.daysRemaining = daysRemaining
    }

    public var isEmpty: Bool {
        odometerRemaining == nil && daysRemaining == nil
    }
}

public enum Formatting {
    public static func vehicleTitle(_ vehicle: Vehicle) -> String {
        if let year = vehicle.year {
            return "\(year) \(vehicle.make) \(vehicle.model)"
        }
        return "\(vehicle.make) \(vehicle.model)"
    }

    public static func odometer(_ value: Int64) -> String {
        let sign = value < 0 ? "-" : ""
        return "\(sign)\(formatGroupedUInt64(absMagnitude(value))) mi"
    }

    public static func odometerMagnitude(_ value: Int64) -> String {
        "\(formatGroupedUInt64(absMagnitude(value))) mi"
    }

    public static func cents(_ costCents: Int64) -> String {
        let sign = costCents < 0 ? "-" : ""
        let absValue = absMagnitude(costCents)
        let whole = absValue / 100
        let frac = absValue % 100
        let wholeStr = formatGroupedUInt64(whole)
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(sign)$\(wholeStr).\(fracStr)"
    }

    public static func editableDollars(fromCents costCents: Int64) -> String {
        let sign = costCents < 0 ? "-" : ""
        let absValue = absMagnitude(costCents)
        let whole = absValue / 100
        let frac = absValue % 100
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(sign)\(whole).\(fracStr)"
    }

    public static func milliunits(_ milliunits: Int64) -> String {
        let sign = milliunits < 0 ? "-" : ""
        let absValue = absMagnitude(milliunits)
        let whole = absValue / 1_000
        let frac = absValue % 1_000
        let d1 = frac / 100
        let d2 = (frac / 10) % 10
        let d3 = frac % 10
        return "\(sign)\(whole).\(d1)\(d2)\(d3)"
    }

    /// Computes effective post-tax fuel price in milliunits (`1/1000` USD/gal) using pure integer
    /// half-up arithmetic in `opendiff-core`: `round((totalCostCents * 10_000) / volumeMilliunits)`.
    public static func effectiveUnitPriceMilliunits(
        totalCostCents: Int64,
        volumeMilliunits: Int64
    ) -> Int64? {
        OpenDiffKit.effectiveUnitPriceMilliunits(
            totalCostCents: totalCostCents,
            volumeMilliunits: volumeMilliunits
        )
    }

    public static func effectiveUnitPriceDisplay(
        totalCostCents: Int64,
        volumeMilliunits: Int64
    ) -> String? {
        effectiveUnitPriceMilliunits(
            totalCostCents: totalCostCents,
            volumeMilliunits: volumeMilliunits
        ).map { "$\(milliunits($0)) /gal" }
    }

    public static func economyHundredths(_ hundredths: Int64) -> String {
        let sign = hundredths < 0 ? "-" : ""
        let absValue = absMagnitude(hundredths)
        let whole = absValue / 100
        let frac = absValue % 100
        let fracStr = frac < 10 ? "0\(frac)" : "\(frac)"
        return "\(sign)\(whole).\(fracStr)"
    }

    public static func importKindTitle(_ kind: ImportKind) -> String {
        switch kind {
        case .service:
            return "Service Records"
        case .repair:
            return "Repair Records"
        case .odometer:
            return "Odometer Logs"
        case .fuel:
            return "Fuel Entries"
        case .rule:
            return "Maintenance Rules"
        case .upgrade:
            return "Modifications / Upgrades"
        }
    }

    public static func serviceKindTitle(_ kind: ServiceKind) -> String {
        switch kind {
        case .service:
            return "Service"
        case .repair:
            return "Repair"
        }
    }

    public static func countdownDisplayTitle(_ display: CountdownDisplay) -> String {
        switch display {
        case .both:
            return "Both"
        case .miles:
            return "Miles"
        case .days:
            return "Days"
        }
    }

    public static let allowedReminderLeadDays: [Int64] = [0, 1, 3, 7, 14, 30]

    public static func calendarUnitTitle(_ unit: CalendarIntervalUnit, plural: Bool = true) -> String {
        switch (unit, plural) {
        case (.days, true):
            return "Days"
        case (.days, false):
            return "Day"
        case (.weeks, true):
            return "Weeks"
        case (.weeks, false):
            return "Week"
        case (.months, true):
            return "Months"
        case (.months, false):
            return "Month"
        case (.years, true):
            return "Years"
        case (.years, false):
            return "Year"
        }
    }

    public static func approximateCalendarIntervalDays(
        value: Int64,
        unit: CalendarIntervalUnit
    ) -> Int64 {
        let clampedValue = max(1, value)
        switch unit {
        case .days:
            return clampedValue
        case .weeks:
            return clampedValue.multipliedReportingOverflow(by: 7).partialValue
        case .months:
            return clampedValue.multipliedReportingOverflow(by: 30).partialValue
        case .years:
            return clampedValue.multipliedReportingOverflow(by: 365).partialValue
        }
    }

    public static func defaultReminderLeadDays(forApproximateIntervalDays days: Int64?) -> Int64 {
        guard let days else {
            return 14
        }
        if days <= 1 {
            return 0
        }
        if days <= 14 {
            return 1
        }
        return 14
    }

    public static func reminderLeadDaysTitle(_ leadDays: Int64) -> String {
        switch leadDays {
        case 0:
            return "On due date"
        case 1:
            return "1 day before"
        case 3:
            return "3 days before"
        case 7:
            return "1 week before"
        case 14:
            return "2 weeks before"
        case 30:
            return "1 month before"
        default:
            return "\(leadDays) days before"
        }
    }

    public static func reminderLeadDaysFooterPhrase(_ leadDays: Int64) -> String {
        switch leadDays {
        case 0:
            return "on date-based due dates"
        case 1:
            return "1 day before date-based due dates"
        case 3:
            return "3 days before date-based due dates"
        case 7:
            return "1 week before date-based due dates"
        case 14:
            return "14 days before date-based due dates"
        case 30:
            return "1 month before date-based due dates"
        default:
            return "\(leadDays) days before date-based due dates"
        }
    }

    public static func calendarCadenceShortLabel(
        value: Int64,
        unit: CalendarIntervalUnit
    ) -> String {
        switch (value, unit) {
        case (1, .days):
            return "Daily"
        case (1, .weeks):
            return "Weekly"
        case (1, .months):
            return "Monthly"
        case (1, .years):
            return "Yearly"
        case (let n, .days):
            return "Every \(n) days"
        case (let n, .weeks):
            return "Every \(n) weeks"
        case (let n, .months):
            return "Every \(n) months"
        case (let n, .years):
            return "Every \(n) years"
        }
    }

    public static func calendarScheduleSummary(
        value: Int64,
        unit: CalendarIntervalUnit,
        anchorDate: String
    ) -> String {
        if value == 1 && unit == .years {
            return "Yearly on \(shortDateLabel(fromIsoDate: anchorDate))"
        }
        return calendarCadenceShortLabel(value: value, unit: unit)
    }

    public static func calendarSchedulePreview(
        anchorDate: String,
        value: Int64,
        unit: CalendarIntervalUnit
    ) -> String? {
        guard value > 0,
              let occurrences = try? previewCalendarOccurrences(
                  anchorDate: anchorDate,
                  value: value,
                  unit: unit,
                  count: 2
              ),
              occurrences.count >= 2 else {
            return nil
        }
        let first = shortDisplayDate(fromIsoDate: occurrences[0])
        let second = shortDisplayDate(fromIsoDate: occurrences[1])
        return "Next: \(first) · Then \(second)"
    }

    /// Resolves which countdown metrics should be displayed for a `MaintenanceStatus`,
    /// honoring `rule.countdownDisplay` while falling back gracefully when only one
    /// interval (`odometerRemaining` or `daysRemaining`) is present.
    public static func visibleCountdownMetrics(
        for status: MaintenanceStatus
    ) -> MaintenanceCountdownMetrics {
        let odom = status.odometerRemaining
        let days = status.daysRemaining

        switch (odom, days) {
        case let (odomValue?, daysValue?):
            switch status.rule.countdownDisplay {
            case .both:
                return MaintenanceCountdownMetrics(odometerRemaining: odomValue, daysRemaining: daysValue)
            case .miles:
                return MaintenanceCountdownMetrics(odometerRemaining: odomValue, daysRemaining: nil)
            case .days:
                return MaintenanceCountdownMetrics(odometerRemaining: nil, daysRemaining: daysValue)
            }
        case let (odomValue?, nil):
            return MaintenanceCountdownMetrics(odometerRemaining: odomValue, daysRemaining: nil)
        case let (nil, daysValue?):
            return MaintenanceCountdownMetrics(odometerRemaining: nil, daysRemaining: daysValue)
        case (nil, nil):
            return MaintenanceCountdownMetrics(odometerRemaining: nil, daysRemaining: nil)
        }
    }

    public static func maintenanceOdometerCountdown(_ remaining: Int64) -> String {
        remaining <= 0
            ? "Overdue by \(odometerMagnitude(remaining))"
            : "\(odometer(remaining)) left"
    }

    public static func maintenanceDaysCountdown(_ remaining: Int64) -> String {
        remaining <= 0
            ? "Overdue by \(absMagnitude(remaining))d"
            : "\(remaining)d left"
    }

    /// Formats a `MaintenanceStatus` countdown string respecting `rule.countdownDisplay`
    /// (`Both`, `Miles`, or `Days`) while falling back gracefully when only one interval
    /// (`odometerRemaining` or `daysRemaining`) is available.
    public static func maintenanceCountdown(_ status: MaintenanceStatus) -> String? {
        let metrics = visibleCountdownMetrics(for: status)
        var parts: [String] = []
        if let odomRemaining = metrics.odometerRemaining {
            parts.append(maintenanceOdometerCountdown(odomRemaining))
        }
        if let daysRemaining = metrics.daysRemaining {
            parts.append(maintenanceDaysCountdown(daysRemaining))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Parses a currency string (e.g., `"45.50"`, `"$1,234.56"`, `"-10"`) into integer cents
    /// without floating-point arithmetic. Empty/whitespace strings return `0`.
    public static func parseCurrencyToCents(_ raw: String) -> Int64? {
        parseScaledDecimal(raw, decimals: 2, emptyValue: 0)
    }

    /// Parses a non-empty currency string (e.g., `"48.72"`, `"$1,234.56"`) into integer cents
    /// without floating-point arithmetic. Empty/whitespace strings return `nil`.
    public static func parseCurrencyCents(_ raw: String) -> Int64? {
        parseScaledDecimal(raw, decimals: 2, emptyValue: nil)
    }

    /// Parses a decimal quantity string (e.g., `"13.450"`) into integer milliunits (1/1000)
    /// without floating-point arithmetic.
    public static func parseDecimalToMilliunits(_ raw: String) -> Int64? {
        parseScaledDecimal(raw, decimals: 3, emptyValue: nil)
    }

    /// Parses a decimal quantity or fuel price string (e.g., `"13.450"`, `"$3.499"`) into
    /// integer milliunits (1/1000) without floating-point arithmetic.
    public static func parseMilliunits(_ raw: String) -> Int64? {
        parseDecimalToMilliunits(raw)
    }

    public static func parseOdometer(_ raw: String) -> Int64? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
        guard !cleaned.isEmpty else { return nil }
        return Int64(cleaned)
    }

    /// Validates an ISO-8601 `YYYY-MM-DD` date string using pure integer calendar checks.
    public static func parseIsoDate(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let bytes = Array(trimmed.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45 else {
            return nil
        }

        func parseAsciiDigits(_ slice: ArraySlice<UInt8>) -> Int? {
            var value = 0
            for byte in slice {
                guard byte >= 48 && byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }

        guard let year = parseAsciiDigits(bytes[0..<4]),
              let month = parseAsciiDigits(bytes[5..<7]),
              let day = parseAsciiDigits(bytes[8..<10]),
              (1900...2100).contains(year),
              (1...12).contains(month) else {
            return nil
        }

        let isLeapYear = (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
        let maxDay: Int
        switch month {
        case 1, 3, 5, 7, 8, 10, 12:
            maxDay = 31
        case 4, 6, 9, 11:
            maxDay = 30
        case 2:
            maxDay = isLeapYear ? 29 : 28
        default:
            return nil
        }

        guard (1...maxDay).contains(day) else {
            return nil
        }
        return trimmed
    }

    /// Cached Gregorian calendar using the current time zone for zero-allocation date conversions.
    private static let cachedCurrentGregorianCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = Calendar.current.timeZone
        return calendar
    }()

    private static func gregorianCalendar(for calendar: Calendar) -> Calendar {
        if calendar == .current, calendar.timeZone == cachedCurrentGregorianCalendar.timeZone {
            return cachedCurrentGregorianCalendar
        }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        return gregorian
    }

    /// Returns today's local date formatted as an ASCII ISO-8601 `YYYY-MM-DD` string in pure Swift.
    public static func todayIsoDateString(date: Date = Date(), calendar: Calendar = .current) -> String {
        isoDate(from: date, calendar: calendar)
    }

    /// Converts a validated ISO-8601 `YYYY-MM-DD` string into a local-noon `Date` in `calendar`
    /// so SwiftUI `DatePicker` controls never exhibit midnight timezone/DST day-shift bugs.
    public static func date(fromIsoDate raw: String, calendar: Calendar = .current) -> Date? {
        guard let normalized = parseIsoDate(raw) else {
            return nil
        }
        let bytes = Array(normalized.utf8)

        func parseAsciiDigits(_ slice: ArraySlice<UInt8>) -> Int {
            var value = 0
            for byte in slice {
                value = value * 10 + Int(byte - 48)
            }
            return value
        }

        let gregorian = gregorianCalendar(for: calendar)

        var components = DateComponents()
        components.calendar = gregorian
        components.timeZone = gregorian.timeZone
        components.year = parseAsciiDigits(bytes[0..<4])
        components.month = parseAsciiDigits(bytes[5..<7])
        components.day = parseAsciiDigits(bytes[8..<10])
        components.hour = 12
        components.minute = 0
        components.second = 0
        return gregorian.date(from: components)
    }

    /// Formats a `Date` strictly as an ASCII ISO-8601 `YYYY-MM-DD` string in `calendar`.
    public static func isoDate(from date: Date, calendar: Calendar = .current) -> String {
        let gregorian = gregorianCalendar(for: calendar)

        let components = gregorian.dateComponents([.year, .month, .day], from: date)
        let year = max(0, min(9999, components.year ?? 1970))
        let month = max(1, min(12, components.month ?? 1))
        let day = max(1, min(31, components.day ?? 1))
        return "\(zeroPad(year, width: 4))-\(zeroPad(month, width: 2))-\(zeroPad(day, width: 2))"
    }

    private static let shortMonthNames = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    private final class LockedShortDisplayDateFormatter: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: DateFormatter

        init(calendar: Calendar) {
            let df = DateFormatter()
            df.calendar = calendar
            df.timeZone = calendar.timeZone
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "MMM d, yyyy"
            self.formatter = df
        }

        func string(from date: Date) -> String {
            lock.lock()
            defer { lock.unlock() }
            return formatter.string(from: date)
        }
    }

    private static let cachedShortDisplayDateFormatter = LockedShortDisplayDateFormatter(
        calendar: cachedCurrentGregorianCalendar
    )

    /// Formats a validated ISO-8601 `"YYYY-MM-DD"` date concisely (e.g., `"Dec 15, 2026"`)
    /// using a cached `DateFormatter` wrapped for strict `Sendable` safety.
    public static func shortDisplayDate(fromIsoDate raw: String) -> String {
        guard let parsed = date(fromIsoDate: raw) else {
            return raw
        }
        return cachedShortDisplayDateFormatter.string(from: parsed)
    }

    /// Formats `"YYYY-MM-DD"` as a compact chart label like `"May 14"` without allocating `DateFormatter`.
    public static func shortDateLabel(fromIsoDate raw: String) -> String {
        let bytes = Array(raw.utf8)
        guard bytes.count >= 10, bytes[4] == 45, bytes[7] == 45,
              let month = parseTwoAsciiDigits(bytes[5], bytes[6]),
              let day = parseTwoAsciiDigits(bytes[8], bytes[9]),
              (1...12).contains(month),
              (1...31).contains(day) else {
            return raw
        }
        return "\(shortMonthNames[month - 1]) \(day)"
    }

    /// Formats `"YYYY-MM"` as a compact chart label like `"May '26"` without allocating `DateFormatter`.
    public static func shortMonthLabel(fromMonthKey key: String) -> String {
        let bytes = Array(key.utf8)
        guard bytes.count >= 7, bytes[4] == 45,
              let yearLow = parseTwoAsciiDigits(bytes[2], bytes[3]),
              let month = parseTwoAsciiDigits(bytes[5], bytes[6]),
              (1...12).contains(month) else {
            return key
        }
        return "\(shortMonthNames[month - 1]) '\(zeroPad(yearLow, width: 2))"
    }

    /// Returns a `Date` anchored to the 1st day of `"YYYY-MM"` at local noon using the cached Gregorian calendar.
    public static func monthDate(fromMonthKey key: String, calendar: Calendar = .current) -> Date? {
        date(fromIsoDate: "\(key)-01", calendar: calendar)
    }

    /// Shifts a validated ISO-8601 `YYYY-MM-DD` string by `months` calendar months.
    public static func isoDateByAddingMonths(
        _ months: Int,
        fromIsoDate raw: String,
        calendar: Calendar = .current
    ) -> String? {
        guard let baseDate = date(fromIsoDate: raw, calendar: calendar) else {
            return nil
        }
        let gregorian = gregorianCalendar(for: calendar)
        guard let shifted = gregorian.date(byAdding: .month, value: months, to: baseDate) else {
            return nil
        }
        return isoDate(from: shifted, calendar: gregorian)
    }

    /// Formats a `0...100` percentage with one decimal digit using pure integer rounding (e.g., `"42.5%"`).
    public static func sharePercentDisplay(_ percent: Double) -> String {
        let tenths = max(0, Int((percent * 10.0).rounded()))
        let whole = tenths / 10
        let frac = tenths % 10
        return "\(whole).\(frac)%"
    }

    private static func parseTwoAsciiDigits(_ high: UInt8, _ low: UInt8) -> Int? {
        guard high >= 48, high <= 57, low >= 48, low <= 57 else {
            return nil
        }
        return Int(high - 48) * 10 + Int(low - 48)
    }

    private static func zeroPad(_ value: Int, width: Int) -> String {
        let raw = String(value)
        if raw.count >= width {
            return raw
        }
        return String(repeating: "0", count: width - raw.count) + raw
    }

    private static func absMagnitude(_ value: Int64) -> UInt64 {
        value < 0 ? UInt64(bitPattern: ~value) &+ 1 : UInt64(value)
    }

    private static func formatGroupedUInt64(_ value: UInt64) -> String {
        let digits = Array(String(value))
        var result = ""
        result.reserveCapacity(digits.count + (digits.count - 1) / 3)
        for (index, ch) in digits.enumerated() {
            if index > 0 && (digits.count - index) % 3 == 0 {
                result.append(",")
            }
            result.append(ch)
        }
        return result
    }

    private static func parseScaledDecimal(_ raw: String, decimals: Int, emptyValue: Int64?) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return emptyValue
        }

        var text = trimmed
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !text.isEmpty else { return nil }

        var sign: Int64 = 1
        if text.hasPrefix("-") {
            sign = -1
            text.removeFirst()
        } else if text.hasPrefix("+") {
            text.removeFirst()
        }
        guard !text.isEmpty else { return nil }

        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }

        let wholePart = String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""
        guard !(wholePart.isEmpty && fracPart.isEmpty) else { return nil }
        guard wholePart.allSatisfy(\.isASCII) && wholePart.allSatisfy(\.isNumber) else { return nil }
        guard fracPart.allSatisfy(\.isASCII) && fracPart.allSatisfy(\.isNumber) else { return nil }

        let wholeVal: Int64
        if wholePart.isEmpty {
            wholeVal = 0
        } else if let parsed = Int64(wholePart) {
            wholeVal = parsed
        } else {
            return nil
        }

        var scale: Int64 = 1
        for _ in 0..<decimals {
            scale *= 10
        }

        let zeroAscii = Character("0").asciiValue ?? 48
        let digits = Array(fracPart)
        var fracVal: Int64 = 0
        for idx in 0..<decimals {
            let digit: Int64
            if idx < digits.count, let ascii = digits[idx].asciiValue {
                digit = Int64(ascii - zeroAscii)
            } else {
                digit = 0
            }
            fracVal = fracVal * 10 + digit
        }
        if digits.count > decimals, let ascii = digits[decimals].asciiValue {
            let roundDigit = Int64(ascii - zeroAscii)
            if roundDigit >= 5 {
                fracVal += 1
            }
        }

        let (scaledWhole, wholeOverflow) = wholeVal.multipliedReportingOverflow(by: scale)
        guard !wholeOverflow else { return nil }
        let (magnitude, addOverflow) = scaledWhole.addingReportingOverflow(fracVal)
        guard !addOverflow else { return nil }
        let (signedValue, signOverflow) = magnitude.multipliedReportingOverflow(by: sign)
        guard !signOverflow else { return nil }
        return signedValue
    }
}
