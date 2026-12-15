import Charts
import OpenDiffKit
import SwiftUI

struct FuelAnalyticsView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @State private var selectedRange: AnalyticsTimeRange = .all
    @State private var selectedEconomyDate: Date?
    @State private var selectedPriceDate: Date?
    @State private var selectedSpendDate: Date?

    var body: some View {
        Group {
            if let analytics = store.preparedVehicleState?.fuelAnalytics, analytics.hasAnyFuelEntries {
                let slice = analytics.slice(for: selectedRange)
                List {
                    rangeSection
                    kpiSummarySection(slice: slice)
                    economyTrendSection(slice: slice)
                    unitPriceTrendSection(slice: slice)
                    monthlySpendSection(slice: slice)
                }
                .listStyle(.insetGrouped)
            } else {
                ContentUnavailableView(
                    "No Fuel Data Yet",
                    systemImage: "fuelpump",
                    description: Text("Log fill-ups on the Fuel & Economy tab to see economy trends, price history, and monthly spend.")
                )
            }
        }
        .navigationTitle("Fuel Analytics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: selectedRange) { _, _ in
            selectedEconomyDate = nil
            selectedPriceDate = nil
            selectedSpendDate = nil
        }
    }

    @ViewBuilder
    private var rangeSection: some View {
        Section {
            Picker("Time Range", selection: $selectedRange) {
                ForEach(AnalyticsTimeRange.allCases) { range in
                    Text(range.rawValue).tag(range)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        }
    }

    @ViewBuilder
    private func kpiSummarySection(slice: PreparedFuelRangeSlice) -> some View {
        Section("Summary (\(slice.range.rawValue))") {
            HStack(spacing: 12) {
                FuelKpiCell(
                    title: "Avg Economy",
                    value: slice.averageEconomyText,
                    accent: .accentColor
                )
                Divider()
                FuelKpiCell(
                    title: "Avg Price",
                    value: slice.averageUnitPriceText,
                    accent: .green
                )
                Divider()
                FuelKpiCell(
                    title: "Total Spend",
                    value: slice.totalSpendText,
                    accent: .indigo
                )
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func economyTrendSection(slice: PreparedFuelRangeSlice) -> some View {
        Section {
            if slice.hasEnoughEconomyData {
                let activePoint = closestEconomyPoint(to: selectedEconomyDate, in: slice.points)
                VStack(alignment: .leading, spacing: 10) {
                    if let activePoint {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(activePoint.shortDateLabel)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(activePoint.economyText)
                                    .font(.title3.weight(.semibold))
                                    .openDiffNumeric()
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(activePoint.distanceText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .openDiffNumeric()
                                Text(activePoint.volumeText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .openDiffNumeric()
                            }
                        }
                    } else {
                        HStack {
                            Text("Full-Tank Efficiency")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("Avg \(slice.averageEconomyText)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .openDiffNumeric()
                        }
                    }

                    Chart {
                        ForEach(slice.points) { point in
                            AreaMark(
                                x: .value("Date", point.date),
                                y: .value("Economy", point.economy)
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [Color.accentColor.opacity(0.24), Color.accentColor.opacity(0.02)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )

                            LineMark(
                                x: .value("Date", point.date),
                                y: .value("Economy", point.economy)
                            )
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .foregroundStyle(Color.accentColor)
                        }

                        if let avg = slice.averageEconomy {
                            RuleMark(y: .value("Average", avg))
                                .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                                .foregroundStyle(.orange)
                        }

                        if let activePoint {
                            RuleMark(x: .value("Selected Date", activePoint.date))
                                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                                .foregroundStyle(.secondary.opacity(0.7))

                            PointMark(
                                x: .value("Selected Date", activePoint.date),
                                y: .value("Economy", activePoint.economy)
                            )
                            .symbolSize(70)
                            .foregroundStyle(Color.accentColor)
                        }
                    }
                    .frame(height: 210)
                    .chartXSelection(value: $selectedEconomyDate)
                    .chartYScale(domain: .automatic(includesZero: false))
                }
                .padding(.vertical, 6)
            } else {
                ContentUnavailableView(
                    "Not Enough Full-Tank Data",
                    systemImage: "chart.xyaxis.line",
                    description: Text("Log at least two full-tank fill-ups in this range to plot efficiency.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Fuel Economy Trend")
        } footer: {
            Text("Derived exclusively from consecutive full-tank fill-ups. Drag across the chart to inspect individual tanks.")
        }
    }

    @ViewBuilder
    private func unitPriceTrendSection(slice: PreparedFuelRangeSlice) -> some View {
        Section {
            if !slice.unitPricePoints.isEmpty {
                let activePoint = closestPricePoint(to: selectedPriceDate, in: slice.unitPricePoints)
                VStack(alignment: .leading, spacing: 10) {
                    if let activePoint {
                        HStack {
                            Text(activePoint.shortDateLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(activePoint.priceText)
                                .font(.headline)
                                .foregroundStyle(.green)
                                .openDiffNumeric()
                        }
                    } else {
                        HStack {
                            Text("Paid per Unit")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text("Avg \(slice.averageUnitPriceText)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .openDiffNumeric()
                        }
                    }

                    Chart {
                        ForEach(slice.unitPricePoints) { point in
                            LineMark(
                                x: .value("Date", point.date),
                                y: .value("Price", point.unitPrice)
                            )
                            .interpolationMethod(.catmullRom)
                            .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                            .foregroundStyle(.green)

                            PointMark(
                                x: .value("Date", point.date),
                                y: .value("Price", point.unitPrice)
                            )
                            .symbolSize(activePoint?.id == point.id ? 75 : 30)
                            .foregroundStyle(.green)
                        }

                        if let activePoint {
                            RuleMark(x: .value("Selected Date", activePoint.date))
                                .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                                .foregroundStyle(.secondary.opacity(0.7))
                        }
                    }
                    .frame(height: 190)
                    .chartXSelection(value: $selectedPriceDate)
                    .chartYScale(domain: .automatic(includesZero: false))
                }
                .padding(.vertical, 6)
            } else {
                ContentUnavailableView(
                    "No Price History",
                    systemImage: "dollarsign.circle",
                    description: Text("Fill-ups with fuel volume and cost in this range will appear here.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Price per Unit Trend")
        }
    }

    @ViewBuilder
    private func monthlySpendSection(slice: PreparedFuelRangeSlice) -> some View {
        Section {
            if !slice.monthlySpend.isEmpty {
                let activeBucket = closestSpendBucket(to: selectedSpendDate, in: slice.monthlySpend)
                VStack(alignment: .leading, spacing: 10) {
                    if let activeBucket {
                        HStack {
                            Text(activeBucket.shortMonthLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(activeBucket.totalSpendText) · \(activeBucket.fillCount) fill\(activeBucket.fillCount == 1 ? "" : "s")")
                                .font(.headline)
                                .foregroundStyle(.indigo)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .openDiffNumeric()
                        }
                    } else {
                        HStack {
                            Text("Monthly Totals")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(slice.totalSpendText)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .openDiffNumeric()
                        }
                    }

                    Chart {
                        ForEach(slice.monthlySpend) { bucket in
                            BarMark(
                                x: .value("Month", bucket.monthDate, unit: .month),
                                y: .value("Spend", bucket.totalSpendDollars)
                            )
                            .cornerRadius(6)
                            .foregroundStyle(Color.indigo.gradient)
                        }
                    }
                    .frame(height: 190)
                    .chartXSelection(value: $selectedSpendDate)
                }
                .padding(.vertical, 6)
            } else {
                ContentUnavailableView(
                    "No Monthly Spend",
                    systemImage: "calendar",
                    description: Text("No fuel purchases found for the selected time window.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Monthly Fuel Spend")
        }
    }

    private func closestEconomyPoint(
        to targetDate: Date?,
        in points: [PreparedFuelEconomyPoint]
    ) -> PreparedFuelEconomyPoint? {
        guard let targetDate else { return nil }
        return points.min {
            abs($0.date.timeIntervalSince(targetDate)) < abs($1.date.timeIntervalSince(targetDate))
        }
    }

    private func closestPricePoint(
        to targetDate: Date?,
        in points: [PreparedFuelPricePoint]
    ) -> PreparedFuelPricePoint? {
        guard let targetDate else { return nil }
        return points.min {
            abs($0.date.timeIntervalSince(targetDate)) < abs($1.date.timeIntervalSince(targetDate))
        }
    }

    private func closestSpendBucket(
        to targetDate: Date?,
        in buckets: [PreparedMonthlyFuelSpend]
    ) -> PreparedMonthlyFuelSpend? {
        guard let targetDate else { return nil }
        return buckets.min {
            abs($0.monthDate.timeIntervalSince(targetDate)) < abs($1.monthDate.timeIntervalSince(targetDate))
        }
    }
}

private struct FuelKpiCell: View {
    let title: String
    let value: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .openDiffNumeric()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
