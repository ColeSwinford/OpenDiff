import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum SmartFuelScanMode: String, Sendable, Equatable, Hashable {
    case pump
    case receipt
}

public enum SmartFuelExtractionSource: String, Sendable, Equatable, Hashable {
    case deterministicRust
    case appleIntelligence
}

public struct SmartFuelScanExtraction: Sendable, Equatable, Hashable {
    public var totalDollars: String?
    public var gallons: String?
    public var isoDate: String?
    public var stationName: String?

    public init(
        totalDollars: String? = nil,
        gallons: String? = nil,
        isoDate: String? = nil,
        stationName: String? = nil
    ) {
        self.totalDollars = totalDollars
        self.gallons = gallons
        self.isoDate = isoDate
        self.stationName = stationName
    }
}

public struct SmartFuelOcrResult: Sendable, Equatable, Hashable {
    public let receipt: ParsedFuelReceipt
    public let stationName: String?
    public let source: SmartFuelExtractionSource
    public let effectiveUnitPriceMilliunits: Int64?

    public init(
        receipt: ParsedFuelReceipt,
        stationName: String? = nil,
        source: SmartFuelExtractionSource,
        effectiveUnitPriceMilliunits: Int64? = nil
    ) {
        self.receipt = receipt
        self.stationName = stationName
        self.source = source
        self.effectiveUnitPriceMilliunits = effectiveUnitPriceMilliunits
    }
}

public enum SmartFuelOcrSolver {
    private static let maxTotalCostCents: Int64 = 10_000_000
    private static let maxVolumeMilliunits: Int64 = 9_999_999
    private static let decimalRecoveryTotalThresholdCents: Int64 = 50_000 // $500.00
    private static let decimalRecoveryVolumeThresholdMilliunits: Int64 = 150_000 // 150.000 gal
    private static let maxBlockSnappedVolumeMilliunits: Int64 = 150_000

    public static var isAppleIntelligenceAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *) {
            return FoundationModelsBridge.isAvailable
        }
        #endif
        return false
    }

    #if canImport(CoreGraphics)
    public static func solve(
        image: CGImage,
        fallbackBlocks: [OcrTextBlock],
        mode: SmartFuelScanMode = .receipt
    ) async -> SmartFuelOcrResult {
        let rawDeterministic = OpenDiffClient.parseFuelReceiptBlocks(fallbackBlocks)
        let cleanDeterministic = sanitizeReceipt(rawDeterministic, mode: mode)

        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *), FoundationModelsBridge.isAvailable {
            if let extraction = await FoundationModelsBridge.extractMultimodal(
                image: image,
                fallbackBlocks: fallbackBlocks,
                mode: mode
            ) {
                return reconcile(
                    extraction: extraction,
                    deterministicFallback: rawDeterministic,
                    fallbackBlocks: fallbackBlocks,
                    mode: mode
                )
            }
        }
        #endif

        return makeResult(receipt: cleanDeterministic, stationName: nil, source: .deterministicRust)
    }
    #endif

    public static func solve(
        blocks: [OcrTextBlock],
        mode: SmartFuelScanMode = .receipt
    ) async -> SmartFuelOcrResult {
        let rawDeterministic = OpenDiffClient.parseFuelReceiptBlocks(blocks)
        let cleanDeterministic = sanitizeReceipt(rawDeterministic, mode: mode)
        guard !blocks.isEmpty else {
            return makeResult(receipt: cleanDeterministic, stationName: nil, source: .deterministicRust)
        }

        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *), FoundationModelsBridge.isAvailable {
            let prompt = formatSpatialLinesPrompt(from: blocks)
            if let extraction = await FoundationModelsBridge.extract(fromPrompt: prompt, mode: mode) {
                return reconcile(
                    extraction: extraction,
                    deterministicFallback: rawDeterministic,
                    fallbackBlocks: blocks,
                    mode: mode
                )
            }
        }
        #endif

        return makeResult(receipt: cleanDeterministic, stationName: nil, source: .deterministicRust)
    }

    public static func solve(
        rawText: String,
        mode: SmartFuelScanMode = .receipt
    ) async -> SmartFuelOcrResult {
        let rawDeterministic = OpenDiffClient.parseFuelReceipt(rawText)
        let cleanDeterministic = sanitizeReceipt(rawDeterministic, mode: mode)
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return makeResult(receipt: cleanDeterministic, stationName: nil, source: .deterministicRust)
        }

        #if canImport(FoundationModels)
        if #available(iOS 27.0, macOS 27.0, *), FoundationModelsBridge.isAvailable {
            let prompt = "Extract fuel transaction fields from this receipt or pump text:\n\(trimmed)"
            if let extraction = await FoundationModelsBridge.extract(fromPrompt: prompt, mode: mode) {
                return reconcile(
                    extraction: extraction,
                    deterministicFallback: rawDeterministic,
                    fallbackBlocks: [],
                    mode: mode
                )
            }
        }
        #endif

        return makeResult(receipt: cleanDeterministic, stationName: nil, source: .deterministicRust)
    }

    /// Formats `OcrTextBlock` rows preserving normalized `(x, y)` coordinates and box height
    /// on the `0..=1000` Vision bottom-left coordinate grid for on-device semantic parsing.
    public static func formatSpatialLinesPrompt(from blocks: [OcrTextBlock]) -> String {
        let sorted = blocks.sorted { lhs, rhs in
            if lhs.yMilli != rhs.yMilli {
                return lhs.yMilli > rhs.yMilli
            }
            return lhs.xMilli < rhs.xMilli
        }

        var lines: [String] = []
        lines.reserveCapacity(sorted.count + 2)
        lines.append("Normalized OCR blocks (x,y in 0..1000 bottom-left origin; higher y is higher on screen; h is height):")
        for block in sorted {
            let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            lines.append("[x:\(block.xMilli) y:\(block.yMilli) h:\(block.heightMilli)] \(trimmed)")
        }
        return lines.joined(separator: "\n")
    }

    /// Strictly parses `SmartFuelScanExtraction` candidate strings through `Formatting`
    /// integer parsers, Vision block decimal snapping, and decimal-less integer recovery without floats.
    /// Never populates `unitPriceMilliunits` or `odometer`.
    public static func validateExtraction(
        _ extraction: SmartFuelScanExtraction,
        fallbackBlocks: [OcrTextBlock] = [],
        mode: SmartFuelScanMode = .receipt
    ) -> SmartFuelOcrResult {
        let totalCostCents = parseTotalCents(
            extraction.totalDollars,
            fallbackBlocks: fallbackBlocks
        )
        let volumeMilliunits = parseGallonsMilliunits(
            extraction.gallons,
            fallbackBlocks: fallbackBlocks
        )

        let date = (mode == .receipt)
            ? extraction.isoDate.flatMap(Formatting.parseIsoDate)
            : nil

        let stationName: String? = (mode == .receipt)
            ? extraction.stationName.flatMap { raw -> String? in
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            : nil

        let receipt = ParsedFuelReceipt(
            totalCostCents: totalCostCents,
            volumeMilliunits: volumeMilliunits,
            unitPriceMilliunits: nil,
            odometer: nil,
            date: date,
            mathConsistent: nil
        )
        return makeResult(receipt: receipt, stationName: stationName, source: .appleIntelligence)
    }

    /// Validates an extraction through the strict integer guardrail (with Vision decimal snapping and
    /// decimal-less recovery), fills any missing fields from `fallbackBlocks` / `deterministicFallback`,
    /// reconciles cash-tendered vs. purchase total mismatches in `.receipt` mode, and always computes
    /// `Effective $/Gal` from Total and Gallons (`unitPriceMilliunits = nil`, `odometer = nil`).
    public static func reconcile(
        extraction: SmartFuelScanExtraction,
        deterministicFallback fallback: ParsedFuelReceipt,
        fallbackBlocks: [OcrTextBlock] = [],
        mode: SmartFuelScanMode = .receipt
    ) -> SmartFuelOcrResult {
        let blockFallback: ParsedFuelReceipt? = fallbackBlocks.isEmpty
            ? nil
            : OpenDiffClient.parseFuelReceiptBlocks(fallbackBlocks)
        let cleanFallback = sanitizeReceipt(blockFallback ?? fallback, mode: mode)
        let validated = validateExtraction(
            extraction,
            fallbackBlocks: fallbackBlocks,
            mode: mode
        )
        let ai = validated.receipt

        let blockSnappedVolume: Int64?
        if ai.volumeMilliunits == nil,
           cleanFallback.volumeMilliunits == nil,
           !fallbackBlocks.isEmpty {
            blockSnappedVolume = findUniqueThreeDecimalVolume(
                in: fallbackBlocks,
                excludingUnitPrice: fallback.unitPriceMilliunits
            )
        } else {
            blockSnappedVolume = nil
        }

        let aiProvidedAnyField = ai.totalCostCents != nil
            || ai.volumeMilliunits != nil
            || ai.date != nil
            || validated.stationName != nil

        var mergedTotal = ai.totalCostCents ?? cleanFallback.totalCostCents
        if mode == .receipt,
           !fallbackBlocks.isEmpty,
           let aiTotal = ai.totalCostCents,
           let detTotal = cleanFallback.totalCostCents,
           aiTotal != detTotal,
           let (cashCents, changeCents) = findReceiptCashTenderAndChange(in: fallbackBlocks) {
            let cashMatchesAi = (cashCents == aiTotal)
            let reconciledViaChange = changeCents.map { cashCents - $0 == detTotal } ?? false
            if cashMatchesAi || reconciledViaChange {
                mergedTotal = detTotal
            }
        }

        let mergedVolume = ai.volumeMilliunits ?? cleanFallback.volumeMilliunits ?? blockSnappedVolume
        let mergedDate = (mode == .receipt) ? (ai.date ?? cleanFallback.date) : nil
        let mergedStationName = (mode == .receipt) ? validated.stationName : nil

        let resolvedSource: SmartFuelExtractionSource = (aiProvidedAnyField || blockSnappedVolume != nil)
            ? .appleIntelligence
            : .deterministicRust

        guard aiProvidedAnyField || blockSnappedVolume != nil else {
            return makeResult(receipt: cleanFallback, stationName: nil, source: .deterministicRust)
        }

        let mergedReceipt = ParsedFuelReceipt(
            totalCostCents: mergedTotal,
            volumeMilliunits: mergedVolume,
            unitPriceMilliunits: nil,
            odometer: nil,
            date: mergedDate,
            mathConsistent: nil
        )
        return makeResult(
            receipt: mergedReceipt,
            stationName: mergedStationName,
            source: resolvedSource
        )
    }

    private static func findReceiptCashTenderAndChange(
        in blocks: [OcrTextBlock]
    ) -> (cashCents: Int64, changeCents: Int64?)? {
        // Group OCR blocks into horizontal rows (~22 milli threshold) so split label/value columns align.
        let sorted = blocks.sorted { lhs, rhs in
            if abs(lhs.yMilli - rhs.yMilli) > 22 {
                return lhs.yMilli > rhs.yMilli
            }
            return lhs.xMilli < rhs.xMilli
        }

        var rows: [[OcrTextBlock]] = []
        for block in sorted {
            if let lastIdx = rows.indices.last,
               let anchor = rows[lastIdx].first,
               abs(anchor.yMilli - block.yMilli) <= 22 {
                rows[lastIdx].append(block)
            } else {
                rows.append([block])
            }
        }

        var cashCents: Int64?
        var changeCents: Int64?

        for row in rows {
            let line = row
                .sorted { $0.xMilli < $1.xMilli }
                .map(\.text)
                .joined(separator: " ")
            let upper = line.uppercased()

            if upper.contains("CHANGE") {
                if let amount = firstCurrencyCents(in: line), changeCents == nil {
                    changeCents = amount
                }
            } else if upper.contains("CASH") || upper.contains("TENDER") {
                if let amount = firstCurrencyCents(in: line), cashCents == nil {
                    cashCents = amount
                }
            }
        }

        guard let cashCents else { return nil }
        return (cashCents: cashCents, changeCents: changeCents)
    }

    private static func firstCurrencyCents(in text: String) -> Int64? {
        let tokens = text
            .split(whereSeparator: { $0.isWhitespace || "|;[]()".contains($0) })
            .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ":,!*/")) }
            .filter { !$0.isEmpty }

        for token in tokens {
            let cleaned = token.replacingOccurrences(of: "$", with: "")
            guard cleaned.contains("."),
                  let cents = Formatting.parseCurrencyCents(cleaned),
                  cents >= 0 else {
                continue
            }
            return cents
        }
        return nil
    }

    private static func parseTotalCents(
        _ raw: String?,
        fallbackBlocks: [OcrTextBlock]
    ) -> Int64? {
        guard let raw else { return nil }
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix("-") else { return nil }

        cleaned = snapDecimalCandidate(
            cleaned,
            fractionDigits: 2,
            stripFuelUnits: false,
            fallbackBlocks: fallbackBlocks
        )

        guard let parsedCents = Formatting.parseCurrencyCents(cleaned), parsedCents > 0 else {
            return nil
        }

        if !hasDecimalPoint(cleaned, stripFuelUnits: false),
           parsedCents > decimalRecoveryTotalThresholdCents {
            let recovered = parsedCents / 100
            guard recovered > 0, recovered <= maxTotalCostCents else {
                return nil
            }
            return recovered
        }

        guard parsedCents <= maxTotalCostCents else {
            return nil
        }
        return parsedCents
    }

    private static func parseGallonsMilliunits(
        _ raw: String?,
        fallbackBlocks: [OcrTextBlock]
    ) -> Int64? {
        guard let raw else { return nil }
        var cleaned = stripFuelUnitSuffixes(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cleaned.isEmpty, !cleaned.hasPrefix("-") else { return nil }

        cleaned = snapDecimalCandidate(
            cleaned,
            fractionDigits: 3,
            stripFuelUnits: true,
            fallbackBlocks: fallbackBlocks
        )

        guard let parsedMilli = Formatting.parseMilliunits(cleaned), parsedMilli > 0 else {
            return nil
        }

        if !hasDecimalPoint(cleaned, stripFuelUnits: true),
           parsedMilli > decimalRecoveryVolumeThresholdMilliunits {
            let recovered = parsedMilli / 1_000
            guard recovered > 0, recovered <= maxVolumeMilliunits else {
                return nil
            }
            return recovered
        }

        guard parsedMilli <= maxVolumeMilliunits else {
            return nil
        }
        return parsedMilli
    }

    private static func snapDecimalCandidate(
        _ raw: String,
        fractionDigits: Int,
        stripFuelUnits: Bool,
        fallbackBlocks: [OcrTextBlock]
    ) -> String {
        guard !fallbackBlocks.isEmpty else { return raw }

        var stripped = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        if stripFuelUnits {
            stripped = stripFuelUnitSuffixes(stripped)
        }
        guard !stripped.isEmpty, !stripped.hasPrefix("-") else {
            return raw
        }
        if stripped.hasPrefix("+") {
            stripped.removeFirst()
        }

        let parts = stripped.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return raw }

        let wholePart = String(parts[0])
        let fracPart = parts.count == 2 ? String(parts[1]) : ""
        guard wholePart.allSatisfy({ $0.isASCII && $0.isNumber }),
              fracPart.allSatisfy({ $0.isASCII && $0.isNumber }) else {
            return raw
        }

        // Preserve values that already carry exact expected decimal precision.
        if parts.count == 2 && fracPart.count == fractionDigits {
            return raw
        }

        let digitsOnly = wholePart + fracPart
        guard !digitsOnly.isEmpty else { return raw }

        let visionDecimals = extractDecimalTokens(from: fallbackBlocks, fractionDigits: fractionDigits)
        if let match = visionDecimals.first(where: { $0.digits == digitsOnly }) {
            return match.token
        }
        return raw
    }

    private static func findUniqueThreeDecimalVolume(
        in blocks: [OcrTextBlock],
        excludingUnitPrice: Int64?
    ) -> Int64? {
        let tokens = extractDecimalTokens(from: blocks, fractionDigits: 3)
        var uniqueMilliunits: [Int64] = []
        for entry in tokens {
            guard let milli = Formatting.parseMilliunits(entry.token),
                  milli > 0,
                  milli <= maxBlockSnappedVolumeMilliunits else {
                continue
            }
            if let unitPrice = excludingUnitPrice, milli == unitPrice {
                continue
            }
            if !uniqueMilliunits.contains(milli) {
                uniqueMilliunits.append(milli)
            }
        }
        return uniqueMilliunits.count == 1 ? uniqueMilliunits[0] : nil
    }

    private static func extractDecimalTokens(
        from blocks: [OcrTextBlock],
        fractionDigits: Int
    ) -> [(token: String, digits: String)] {
        var results: [(token: String, digits: String)] = []
        var seen = Set<String>()

        for block in blocks {
            let rawTokens = block.text
                .split(whereSeparator: { $0.isWhitespace || "|;[]()".contains($0) })
                .map { String($0).trimmingCharacters(in: CharacterSet(charactersIn: ":,!*/")) }
                .filter { !$0.isEmpty }

            for rawToken in rawTokens {
                var tok = stripFuelUnitSuffixes(rawToken)
                    .replacingOccurrences(of: "$", with: "")
                    .replacingOccurrences(of: ",", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

                let parts = tok.split(separator: ".", omittingEmptySubsequences: false)
                guard parts.count == 2 else { continue }

                let rawWhole = String(parts[0])
                let frac = String(parts[1])
                let whole = rawWhole.isEmpty ? "0" : rawWhole
                guard whole.allSatisfy({ $0.isASCII && $0.isNumber }),
                      frac.count == fractionDigits,
                      frac.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                    continue
                }

                tok = "\(whole).\(frac)"
                let digits = whole + frac
                if seen.insert(tok).inserted {
                    results.append((token: tok, digits: digits))
                }
            }
        }
        return results
    }

    private static func stripFuelUnitSuffixes(_ value: String) -> String {
        var tok = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = tok.uppercased()
        for unitSuffix in [
            "/GALLONS", "/GALLON", "/GALS", "/GAL", "/LTR", "/G", "/L",
            "GALLONS", "GALLON", "GALS", "GAL", "LITERS", "LITRES", "LTR"
        ] {
            if upper.hasSuffix(unitSuffix), tok.count > unitSuffix.count {
                tok = String(tok.dropLast(unitSuffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        return tok
    }

    private static func hasDecimalPoint(_ value: String, stripFuelUnits: Bool) -> Bool {
        var text = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        if stripFuelUnits {
            text = stripFuelUnitSuffixes(text)
        }
        return text.contains(".")
    }

    private static func sanitizeReceipt(
        _ receipt: ParsedFuelReceipt,
        mode: SmartFuelScanMode
    ) -> ParsedFuelReceipt {
        ParsedFuelReceipt(
            totalCostCents: receipt.totalCostCents,
            volumeMilliunits: receipt.volumeMilliunits,
            unitPriceMilliunits: nil,
            odometer: nil,
            date: mode == .receipt ? receipt.date : nil,
            mathConsistent: nil
        )
    }

    private static func makeResult(
        receipt: ParsedFuelReceipt,
        stationName: String?,
        source: SmartFuelExtractionSource
    ) -> SmartFuelOcrResult {
        let effectivePrice: Int64?
        if let total = receipt.totalCostCents,
           let volume = receipt.volumeMilliunits,
           total > 0,
           volume > 0 {
            effectivePrice = OpenDiffClient.effectiveUnitPriceMilliunits(
                totalCostCents: total,
                volumeMilliunits: volume
            )
        } else {
            effectivePrice = nil
        }

        return SmartFuelOcrResult(
            receipt: receipt,
            stationName: stationName,
            source: source,
            effectiveUnitPriceMilliunits: effectivePrice
        )
    }
}

#if canImport(FoundationModels)
@available(iOS 27.0, macOS 27.0, *)
@Generable
private struct SmartPumpScanGenerable {
    @Guide(description: "Total fuel purchase amount in dollars. Pump and receipt dollar totals always have 2 decimal places for cents (e.g., 33.00, 40.00, 238.83) — never omit the decimal point. Omit currency symbols. Return nil if not clearly legible.")
    var totalDollars: String?

    @Guide(description: "Total fuel volume in gallons. Pump and receipt fuel volumes always have 3 decimal places for thousandths of a gallon (e.g., 8.164, 14.644, 22.014, 30.007) — never omit the decimal point. Omit unit words. Return nil if not clearly legible.")
    var gallons: String?

    var extraction: SmartFuelScanExtraction {
        SmartFuelScanExtraction(
            totalDollars: totalDollars,
            gallons: gallons,
            isoDate: nil,
            stationName: nil
        )
    }
}

@available(iOS 27.0, macOS 27.0, *)
@Generable
private struct SmartReceiptScanGenerable {
    @Guide(description: "Final post-tax purchase total amount in dollars. Never return CASH, CASH TENDERED, TENDER, PAID, or CHANGE amounts; purchase total equals Cash Tendered minus Change Due. Pump and receipt dollar totals always have 2 decimal places for cents (e.g., 33.00, 40.00, 238.83) — never omit the decimal point. Omit currency symbols. Return nil if not clearly legible.")
    var totalDollars: String?

    @Guide(description: "Total fuel volume in gallons. Pump and receipt fuel volumes always have 3 decimal places for thousandths of a gallon (e.g., 8.164, 14.644, 22.014, 30.007) — never omit the decimal point. Omit unit words. Return nil if not clearly legible.")
    var gallons: String?

    @Guide(description: "Transaction calendar date formatted as four-digit year, two-digit month, and two-digit day separated by hyphens (ISO-8601 YYYY-MM-DD). Return nil if not clearly legible.")
    var isoDate: String?

    @Guide(description: "Fuel station or merchant brand name only if clearly printed. Return nil if not clearly legible.")
    var stationName: String?

    var extraction: SmartFuelScanExtraction {
        SmartFuelScanExtraction(
            totalDollars: totalDollars,
            gallons: gallons,
            isoDate: isoDate,
            stationName: stationName
        )
    }
}

@available(iOS 27.0, macOS 27.0, *)
private enum FoundationModelsBridge {
    private static func instructionsText(for mode: SmartFuelScanMode) -> String {
        switch mode {
        case .pump:
            return """
                You extract only total dollar cost and total gallons from a fuel pump display photo and supplementary OCR text.
                Rules:
                - Pump and receipt dollar totals always have 2 decimal places (cents, e.g. 33.00, 40.00, 238.83) — never omit the decimal point.
                - Pump and receipt fuel volumes always have 3 decimal places (thousandths of a gallon, e.g. 8.164, 14.644, 22.014, 30.007) — never omit the decimal point.
                - Never extract price per gallon, date, station name, or odometer.
                - Return nil if a number is not clearly legible rather than guessing.
                - Output numeric values without currency symbols or unit words.
                """
        case .receipt:
            return """
                You extract total dollar cost, total gallons, transaction date, and station name from a fuel station receipt photo and supplementary OCR text.
                Rules:
                - Prefer the final post-tax purchase total over any subtotal or car-wash promotion.
                - Ignore tender and change lines (CASH, CASH TENDERED, TENDER, PAID, CHANGE, CHANGE DUE). When cash tendered and change appear, purchase total equals Cash minus Change.
                - Pump and receipt dollar totals always have 2 decimal places (cents, e.g. 33.00, 40.00, 238.83) — never omit the decimal point.
                - Pump and receipt fuel volumes always have 3 decimal places (thousandths of a gallon, e.g. 8.164, 14.644, 22.014, 30.007) — never omit the decimal point.
                - Never extract price per gallon or odometer.
                - Return nil if a number or field is not clearly legible rather than guessing.
                - Output numeric values without currency symbols or unit words.
                """
        }
    }

    static var isAvailable: Bool {
        SystemLanguageModel.default.availability == .available
    }

    static func extract(
        fromPrompt prompt: String,
        mode: SmartFuelScanMode
    ) async -> SmartFuelScanExtraction? {
        guard isAvailable else {
            return nil
        }

        let session = LanguageModelSession(instructions: instructionsText(for: mode))
        do {
            switch mode {
            case .pump:
                let response = try await session.respond(
                    to: prompt,
                    generating: SmartPumpScanGenerable.self
                )
                return response.content.extraction
            case .receipt:
                let response = try await session.respond(
                    to: prompt,
                    generating: SmartReceiptScanGenerable.self
                )
                return response.content.extraction
            }
        } catch {
            return nil
        }
    }

    #if canImport(CoreGraphics)
    static func extractMultimodal(
        image: CGImage,
        fallbackBlocks: [OcrTextBlock],
        mode: SmartFuelScanMode
    ) async -> SmartFuelScanExtraction? {
        guard isAvailable else {
            return nil
        }

        let session = LanguageModelSession(instructions: instructionsText(for: mode))
        let spatialContext = fallbackBlocks.isEmpty
            ? "No supplementary OCR blocks were detected; inspect the attached image directly and return nil for any unclear field."
            : SmartFuelOcrSolver.formatSpatialLinesPrompt(from: fallbackBlocks)
        let modeSubject = mode == .pump
            ? "fuel pump display"
            : "fuel station receipt"
        let textContext = """
            Inspect the attached still image of a \(modeSubject) and extract only fields that are clearly legible.
            Supplementary normalized OCR blocks:
            \(spatialContext)
            """

        let prompt = Prompt {
            textContext
            Attachment(image)
        }

        do {
            switch mode {
            case .pump:
                let response = try await session.respond(
                    to: prompt,
                    generating: SmartPumpScanGenerable.self
                )
                return response.content.extraction
            case .receipt:
                let response = try await session.respond(
                    to: prompt,
                    generating: SmartReceiptScanGenerable.self
                )
                return response.content.extraction
            }
        } catch {
            return nil
        }
    }
    #endif
}
#endif
