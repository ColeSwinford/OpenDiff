import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import OpenDiffKit
import XCTest

final class SmartFuelOcrSolverTests: XCTestCase {
    func testAsyncSolveFallsBackToDeterministicRustAndNeverPopulatesUnitPriceOrOdometer() async {
        // Bezel $ + stacked dual-register layout without PPG
        let bezelBlocks = [
            OcrTextBlock(text: "$", xMilli: 70, yMilli: 755, widthMilli: 45, heightMilli: 110, confidenceMilli: 960),
            OcrTextBlock(text: "40.00", xMilli: 410, yMilli: 740, widthMilli: 340, heightMilli: 120, confidenceMilli: 990),
            OcrTextBlock(text: "THIS SALE", xMilli: 160, yMilli: 670, widthMilli: 390, heightMilli: 34, confidenceMilli: 970),
            OcrTextBlock(text: "23.683", xMilli: 400, yMilli: 500, widthMilli: 350, heightMilli: 118, confidenceMilli: 990),
            OcrTextBlock(text: "GALLONS", xMilli: 165, yMilli: 435, widthMilli: 370, heightMilli: 34, confidenceMilli: 970),
        ]

        let spatialPrompt = SmartFuelOcrSolver.formatSpatialLinesPrompt(from: bezelBlocks)
        XCTAssertTrue(spatialPrompt.contains("[x:410 y:740 h:120] 40.00"))
        XCTAssertTrue(spatialPrompt.contains("[x:400 y:500 h:118] 23.683"))

        let blockResult = await SmartFuelOcrSolver.solve(blocks: bezelBlocks, mode: .pump)
        if !SmartFuelOcrSolver.isAppleIntelligenceAvailable {
            XCTAssertEqual(blockResult.source, .deterministicRust)
        }
        XCTAssertEqual(blockResult.receipt.totalCostCents, 4_000)
        XCTAssertEqual(blockResult.receipt.volumeMilliunits, 23_683)
        XCTAssertNil(blockResult.receipt.unitPriceMilliunits)
        XCTAssertNil(blockResult.receipt.odometer)
        XCTAssertNil(blockResult.receipt.date)
        XCTAssertNil(blockResult.stationName)
        XCTAssertNil(blockResult.receipt.mathConsistent)
        XCTAssertEqual(blockResult.effectiveUnitPriceMilliunits, 1_689)

        let rawText = """
        SALE $48.72
        GALLONS 13.924
        PRICE/GAL $3.49 9/10
        DATE 03/15/2026
        ODO 45,120
        """

        let receiptTextResult = await SmartFuelOcrSolver.solve(rawText: rawText, mode: .receipt)
        if !SmartFuelOcrSolver.isAppleIntelligenceAvailable {
            XCTAssertEqual(receiptTextResult.source, .deterministicRust)
        }
        XCTAssertEqual(receiptTextResult.receipt.totalCostCents, 4_872)
        XCTAssertEqual(receiptTextResult.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(receiptTextResult.receipt.unitPriceMilliunits)
        XCTAssertNil(receiptTextResult.receipt.odometer)
        XCTAssertEqual(receiptTextResult.receipt.date, "2026-03-15")
        XCTAssertNil(receiptTextResult.receipt.mathConsistent)
        XCTAssertEqual(receiptTextResult.effectiveUnitPriceMilliunits, 3_499)

        let pumpTextResult = await SmartFuelOcrSolver.solve(rawText: rawText, mode: .pump)
        XCTAssertEqual(pumpTextResult.receipt.totalCostCents, 4_872)
        XCTAssertEqual(pumpTextResult.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(pumpTextResult.receipt.unitPriceMilliunits)
        XCTAssertNil(pumpTextResult.receipt.odometer)
        XCTAssertNil(pumpTextResult.receipt.date)
        XCTAssertNil(pumpTextResult.stationName)
        XCTAssertEqual(pumpTextResult.effectiveUnitPriceMilliunits, 3_499)
    }

    func testIntegerGuardrailDecimalRecoveryAndVisionSnapping() {
        let validReceipt = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(
                totalDollars: " $48.72 ",
                gallons: "13.924",
                isoDate: "2026-03-15",
                stationName: "  Shell #412  "
            ),
            mode: .receipt
        )
        XCTAssertEqual(validReceipt.source, .appleIntelligence)
        XCTAssertEqual(validReceipt.receipt.totalCostCents, 4_872)
        XCTAssertEqual(validReceipt.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(validReceipt.receipt.unitPriceMilliunits)
        XCTAssertNil(validReceipt.receipt.odometer)
        XCTAssertEqual(validReceipt.receipt.date, "2026-03-15")
        XCTAssertNil(validReceipt.receipt.mathConsistent)
        XCTAssertEqual(validReceipt.stationName, "Shell #412")
        XCTAssertEqual(validReceipt.effectiveUnitPriceMilliunits, 3_499)

        // Pump mode drops isoDate and stationName even if populated on extraction
        let validPump = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(
                totalDollars: "48.72",
                gallons: "13.924",
                isoDate: "2026-03-15",
                stationName: "Shell #412"
            ),
            mode: .pump
        )
        XCTAssertEqual(validPump.receipt.totalCostCents, 4_872)
        XCTAssertEqual(validPump.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(validPump.receipt.unitPriceMilliunits)
        XCTAssertNil(validPump.receipt.odometer)
        XCTAssertNil(validPump.receipt.date)
        XCTAssertNil(validPump.stationName)
        XCTAssertEqual(validPump.effectiveUnitPriceMilliunits, 3_499)

        // Vision block decimal snapping: "3300" + Vision "33.00" -> 3300 cents ($33.00),
        // and "22014" + Vision "22.014" -> 22014 milliunits (22.014 gal)
        let visionBlocks = [
            OcrTextBlock(text: "$33.00", xMilli: 300, yMilli: 740, widthMilli: 240, heightMilli: 90, confidenceMilli: 990),
            OcrTextBlock(text: "22.014 GAL", xMilli: 300, yMilli: 520, widthMilli: 260, heightMilli: 90, confidenceMilli: 990),
        ]
        let visionSnapped = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(
                totalDollars: "3300",
                gallons: "22014"
            ),
            fallbackBlocks: visionBlocks,
            mode: .pump
        )
        XCTAssertEqual(visionSnapped.receipt.totalCostCents, 3_300)
        XCTAssertEqual(visionSnapped.receipt.volumeMilliunits, 22_014)
        XCTAssertNil(visionSnapped.receipt.unitPriceMilliunits)
        XCTAssertNil(visionSnapped.receipt.odometer)
        XCTAssertEqual(visionSnapped.effectiveUnitPriceMilliunits, 1_499)

        // Decimal-less integer recovery without Vision blocks:
        // "23883" -> 23883 cents ($238.83), "14644" -> 14644 milliunits (14.644 gal)
        let integerRecovered = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(
                totalDollars: "23883",
                gallons: "14644"
            ),
            mode: .pump
        )
        XCTAssertEqual(integerRecovered.receipt.totalCostCents, 23_883)
        XCTAssertEqual(integerRecovered.receipt.volumeMilliunits, 14_644)
        XCTAssertNil(integerRecovered.receipt.unitPriceMilliunits)
        XCTAssertNil(integerRecovered.receipt.odometer)

        // Additional decimal-less pump examples: "8164" -> 8.164 gal, "30007" -> 30.007 gal
        let moreRecovered = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(totalDollars: "3300", gallons: "30007"),
            mode: .pump
        )
        XCTAssertEqual(moreRecovered.receipt.totalCostCents, 3_300)
        XCTAssertEqual(moreRecovered.receipt.volumeMilliunits, 30_007)
        XCTAssertNil(moreRecovered.receipt.unitPriceMilliunits)

        let eightGallon = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(totalDollars: "40", gallons: "8164"),
            mode: .pump
        )
        XCTAssertEqual(eightGallon.receipt.totalCostCents, 4_000)
        XCTAssertEqual(eightGallon.receipt.volumeMilliunits, 8_164)
        XCTAssertNil(eightGallon.receipt.unitPriceMilliunits)

        // Reject negative, zero, non-numeric, and invalid ISO dates
        let invalid = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(
                totalDollars: "-48.72",
                gallons: "0.000",
                isoDate: "2026-02-30",
                stationName: "   "
            ),
            mode: .receipt
        )
        XCTAssertNil(invalid.receipt.totalCostCents)
        XCTAssertNil(invalid.receipt.volumeMilliunits)
        XCTAssertNil(invalid.receipt.unitPriceMilliunits)
        XCTAssertNil(invalid.receipt.odometer)
        XCTAssertNil(invalid.receipt.date)
        XCTAssertNil(invalid.receipt.mathConsistent)
        XCTAssertNil(invalid.stationName)
        XCTAssertNil(invalid.effectiveUnitPriceMilliunits)

        // Blank total string must remain nil rather than coercing to $0.00
        let blankTotal = SmartFuelOcrSolver.validateExtraction(
            SmartFuelScanExtraction(totalDollars: "   ", gallons: "10.000"),
            mode: .pump
        )
        XCTAssertNil(blankTotal.receipt.totalCostCents)
        XCTAssertEqual(blankTotal.receipt.volumeMilliunits, 10_000)
        XCTAssertNil(blankTotal.receipt.unitPriceMilliunits)
        XCTAssertNil(blankTotal.receipt.odometer)
        XCTAssertNil(blankTotal.effectiveUnitPriceMilliunits)
    }

    func testReconcileReceiptFallbackVisionNilRecoveryAndZeroUnitPrice() {
        let verifiedFallback = ParsedFuelReceipt(
            totalCostCents: 4_872,
            volumeMilliunits: 13_924,
            unitPriceMilliunits: 3_499,
            odometer: 45_120,
            date: "2026-03-15",
            mathConsistent: true
        )

        // All-invalid AI output falls back cleanly to deterministicRust with unitPriceMilliunits & odometer nil
        let allInvalid = SmartFuelOcrSolver.reconcile(
            extraction: SmartFuelScanExtraction(
                totalDollars: "not-money",
                gallons: "-5",
                isoDate: "03/15/2026",
                stationName: ""
            ),
            deterministicFallback: verifiedFallback,
            mode: .receipt
        )
        XCTAssertEqual(allInvalid.source, .deterministicRust)
        XCTAssertEqual(allInvalid.receipt.totalCostCents, 4_872)
        XCTAssertEqual(allInvalid.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(allInvalid.receipt.unitPriceMilliunits)
        XCTAssertNil(allInvalid.receipt.odometer)
        XCTAssertNil(allInvalid.receipt.mathConsistent)
        XCTAssertEqual(allInvalid.effectiveUnitPriceMilliunits, 3_499)

        // Receipt label-paired fallback: AI extracts total, date, station while leaving gallons nil;
        // OpenDiffClient.parseFuelReceiptBlocks fills missing volumeMilliunits while unitPriceMilliunits stays nil.
        let receiptBlocks = [
            OcrTextBlock(text: "TOTAL $48.72", xMilli: 200, yMilli: 760, widthMilli: 420, heightMilli: 60, confidenceMilli: 990),
            OcrTextBlock(text: "GALLONS 13.924", xMilli: 200, yMilli: 620, widthMilli: 420, heightMilli: 60, confidenceMilli: 990),
            OcrTextBlock(text: "PRICE/GAL $3.499", xMilli: 200, yMilli: 520, widthMilli: 420, heightMilli: 60, confidenceMilli: 990),
        ]
        let deterministicFromBlocks = OpenDiffClient.parseFuelReceiptBlocks(receiptBlocks)
        let receiptMerged = SmartFuelOcrSolver.reconcile(
            extraction: SmartFuelScanExtraction(
                totalDollars: "48.72",
                gallons: nil,
                isoDate: "2026-04-02",
                stationName: "Chevron"
            ),
            deterministicFallback: deterministicFromBlocks,
            fallbackBlocks: receiptBlocks,
            mode: .receipt
        )
        XCTAssertEqual(receiptMerged.source, .appleIntelligence)
        XCTAssertEqual(receiptMerged.receipt.totalCostCents, 4_872)
        XCTAssertEqual(receiptMerged.receipt.volumeMilliunits, 13_924)
        XCTAssertNil(receiptMerged.receipt.unitPriceMilliunits)
        XCTAssertNil(receiptMerged.receipt.odometer)
        XCTAssertEqual(receiptMerged.receipt.date, "2026-04-02")
        XCTAssertEqual(receiptMerged.stationName, "Chevron")
        XCTAssertEqual(receiptMerged.effectiveUnitPriceMilliunits, 3_499)

        // Vision 3-decimal token recovery when AI returns gallons == nil and fallback has only unlabeled block
        let unlabeledVolumeBlocks = [
            OcrTextBlock(text: "22.014", xMilli: 400, yMilli: 500, widthMilli: 280, heightMilli: 110, confidenceMilli: 980),
        ]
        let nilVolumeRecovered = SmartFuelOcrSolver.reconcile(
            extraction: SmartFuelScanExtraction(
                totalDollars: "3300",
                gallons: nil
            ),
            deterministicFallback: ParsedFuelReceipt(
                totalCostCents: nil,
                volumeMilliunits: nil,
                unitPriceMilliunits: nil,
                odometer: nil,
                date: nil,
                mathConsistent: nil
            ),
            fallbackBlocks: unlabeledVolumeBlocks,
            mode: .pump
        )
        XCTAssertEqual(nilVolumeRecovered.source, .appleIntelligence)
        XCTAssertEqual(nilVolumeRecovered.receipt.totalCostCents, 3_300)
        XCTAssertEqual(nilVolumeRecovered.receipt.volumeMilliunits, 22_014)
        XCTAssertNil(nilVolumeRecovered.receipt.unitPriceMilliunits)
        XCTAssertNil(nilVolumeRecovered.receipt.odometer)
        XCTAssertEqual(nilVolumeRecovered.effectiveUnitPriceMilliunits, 1_499)
    }

    func testReceiptCashTenderAndChangeReconciliationPrefersPurchaseTotal() async {
        let blocks = [
            OcrTextBlock(text: "SUNSET STATION #42", xMilli: 220, yMilli: 930, widthMilli: 560, heightMilli: 30, confidenceMilli: 985),
            OcrTextBlock(text: "DATE 05/18/2026", xMilli: 110, yMilli: 850, widthMilli: 330, heightMilli: 24, confidenceMilli: 980),
            OcrTextBlock(text: "6.585 GAL @ $2.999/GAL", xMilli: 110, yMilli: 750, widthMilli: 660, heightMilli: 26, confidenceMilli: 990),
            OcrTextBlock(text: "TOTAL", xMilli: 110, yMilli: 515, widthMilli: 160, heightMilli: 32, confidenceMilli: 995),
            OcrTextBlock(text: "$19.75", xMilli: 690, yMilli: 515, widthMilli: 180, heightMilli: 32, confidenceMilli: 995),
            OcrTextBlock(text: "CASH", xMilli: 110, yMilli: 430, widthMilli: 140, heightMilli: 28, confidenceMilli: 990),
            OcrTextBlock(text: "$20.00", xMilli: 690, yMilli: 430, widthMilli: 180, heightMilli: 28, confidenceMilli: 990),
            OcrTextBlock(text: "CHANGE", xMilli: 110, yMilli: 365, widthMilli: 190, heightMilli: 28, confidenceMilli: 990),
            OcrTextBlock(text: "$0.25", xMilli: 715, yMilli: 365, widthMilli: 155, heightMilli: 28, confidenceMilli: 990),
        ]

        let solved = await SmartFuelOcrSolver.solve(blocks: blocks, mode: .receipt)
        XCTAssertEqual(solved.receipt.totalCostCents, 1_975)
        XCTAssertEqual(solved.receipt.volumeMilliunits, 6_585)
        XCTAssertEqual(solved.receipt.date, "2026-05-18")
        XCTAssertEqual(solved.effectiveUnitPriceMilliunits, 2_999)

        // Even if AI returns cash tendered ($20.00), reconcile corrects it to $19.75 (Cash - Change).
        let deterministic = OpenDiffClient.parseFuelReceiptBlocks(blocks)
        let reconciled = SmartFuelOcrSolver.reconcile(
            extraction: SmartFuelScanExtraction(
                totalDollars: "20.00",
                gallons: "6.585",
                isoDate: "2026-05-18",
                stationName: "Sunset Station #42"
            ),
            deterministicFallback: deterministic,
            fallbackBlocks: blocks,
            mode: .receipt
        )
        XCTAssertEqual(reconciled.receipt.totalCostCents, 1_975)
        XCTAssertEqual(reconciled.receipt.volumeMilliunits, 6_585)
        XCTAssertEqual(reconciled.stationName, "Sunset Station #42")
        XCTAssertEqual(reconciled.effectiveUnitPriceMilliunits, 2_999)
    }

    #if canImport(CoreGraphics)
    func testAsyncSolveImageFallsBackToFallbackBlocksWhenUnavailable() async throws {
        let context = CGContext(
            data: nil,
            width: 8,
            height: 8,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        let cgImage = try XCTUnwrap(context?.makeImage())

        let fallbackBlocks = [
            OcrTextBlock(text: "$", xMilli: 70, yMilli: 755, widthMilli: 45, heightMilli: 110, confidenceMilli: 960),
            OcrTextBlock(text: "40.00", xMilli: 410, yMilli: 740, widthMilli: 340, heightMilli: 120, confidenceMilli: 990),
            OcrTextBlock(text: "THIS SALE", xMilli: 160, yMilli: 670, widthMilli: 390, heightMilli: 34, confidenceMilli: 970),
            OcrTextBlock(text: "23.683", xMilli: 400, yMilli: 500, widthMilli: 350, heightMilli: 118, confidenceMilli: 990),
            OcrTextBlock(text: "GALLONS", xMilli: 165, yMilli: 435, widthMilli: 370, heightMilli: 34, confidenceMilli: 970),
        ]

        let result = await SmartFuelOcrSolver.solve(image: cgImage, fallbackBlocks: fallbackBlocks, mode: .pump)
        if !SmartFuelOcrSolver.isAppleIntelligenceAvailable {
            XCTAssertEqual(result.source, .deterministicRust)
        }
        XCTAssertEqual(result.receipt.totalCostCents, 4_000)
        XCTAssertEqual(result.receipt.volumeMilliunits, 23_683)
        XCTAssertNil(result.receipt.unitPriceMilliunits)
        XCTAssertNil(result.receipt.odometer)
        XCTAssertNil(result.receipt.date)
        XCTAssertEqual(result.effectiveUnitPriceMilliunits, 1_689)
    }
    #endif
}
