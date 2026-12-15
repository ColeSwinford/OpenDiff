import Charts
import OpenDiffKit
import SwiftUI

struct VehicleAnalyticsView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @State private var selectedMonthDate: Date?

    var body: some View {
        Group {
            if let prepared = store.preparedVehicleState {
                let analytics = prepared.vehicleAnalytics
                List {
                    totalCostOfOwnershipSection(analytics: analytics, vehicleTitle: prepared.vehicleTitle)
                    modificationSpendSection(analytics: analytics)
                    monthlyActivitySection(analytics: analytics)
                }
                .listStyle(.insetGrouped)
            } else {
                ContentUnavailableView(
                    "No Vehicle Selected",
                    systemImage: "car",
                    description: Text("Add or select a vehicle in the Garage tab to view cost of ownership and activity analytics.")
                )
            }
        }
        .navigationTitle("Vehicle Analytics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }

    @ViewBuilder
    private func totalCostOfOwnershipSection(analytics: PreparedVehicleAnalytics, vehicleTitle: String) -> some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Total Ownership Cost")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(analytics.totalSpendText)
                        .font(.title2.weight(.bold))
                        .openDiffNumeric()
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    Text("Cost per Distance")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(analytics.costPerDistanceText)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(analytics.costPerDistanceText == "—" ? .secondary : .primary)
                        .openDiffNumeric()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 4)

            if analytics.hasSpendData {
                let nonZeroSlices = analytics.ownershipSlices.filter { $0.totalCents > 0 }
                Chart(nonZeroSlices) { slice in
                    SectorMark(
                        angle: .value("Cost", slice.dollars),
                        innerRadius: .ratio(0.62),
                        angularInset: 2
                    )
                    .cornerRadius(4)
                    .foregroundStyle(color(for: slice.category))
                }
                .frame(height: 210)
                .chartBackground { proxy in
                    GeometryReader { geometry in
                        if let anchor = proxy.plotFrame {
                            let frame = geometry[anchor]
                            VStack(spacing: 2) {
                                Text("Total")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(analytics.totalSpendText)
                                    .font(.headline)
                                    .openDiffNumeric()
                            }
                            .position(x: frame.midX, y: frame.midY)
                        }
                    }
                }
                .padding(.vertical, 6)

                ForEach(analytics.ownershipSlices) { slice in
                    HStack(spacing: 10) {
                        Circle()
                            .fill(color(for: slice.category))
                            .frame(width: 10, height: 10)
                        Text(slice.category.rawValue)
                            .font(.subheadline)
                        Spacer()
                        Text(slice.formattedAmount)
                            .font(.subheadline.weight(.semibold))
                            .openDiffNumeric()
                        Text(slice.formattedShare)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, alignment: .trailing)
                            .openDiffNumeric()
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Expenses Recorded",
                    systemImage: "dollarsign.circle",
                    description: Text("Fuel purchases, service records, and modifications for \(vehicleTitle) will roll up here.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Total Cost of Ownership")
        } footer: {
            Text("Combines fuel, service & repairs, and build modifications. Cost per distance shows \"—\" until at least 1 mi/km is logged.")
        }
    }

    @ViewBuilder
    private func modificationSpendSection(analytics: PreparedVehicleAnalytics) -> some View {
        Section {
            if !analytics.modCategorySpend.isEmpty {
                let chartHeight = CGFloat(max(150, analytics.modCategorySpend.count * 38))
                Chart(analytics.modCategorySpend) { item in
                    BarMark(
                        x: .value("Spend", item.dollars),
                        y: .value("Category", item.category)
                    )
                    .cornerRadius(5)
                    .foregroundStyle(Color.purple.gradient)
                    .annotation(position: .trailing, spacing: 6) {
                        Text(item.formattedAmount)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .openDiffNumeric()
                    }
                }
                .frame(height: chartHeight)
                .padding(.vertical, 6)

                ForEach(analytics.modCategorySpend) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.category)
                                .font(.subheadline.weight(.medium))
                            Text(item.partCountText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.formattedAmount)
                            .font(.subheadline.weight(.semibold))
                            .openDiffNumeric()
                    }
                }
            } else {
                ContentUnavailableView(
                    "No Modification Spend",
                    systemImage: "wrench.adjustable",
                    description: Text("Log upgrades on the Mods & Build tab to compare spend by category.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Modification Spend by Category")
        }
    }

    @ViewBuilder
    private func monthlyActivitySection(analytics: PreparedVehicleAnalytics) -> some View {
        Section {
            if !analytics.monthlyActivity.isEmpty {
                let activeMonth = closestMonthBucket(to: selectedMonthDate, in: analytics.monthlyActivity)
                VStack(alignment: .leading, spacing: 12) {
                    if let activeMonth {
                        HStack {
                            Text(activeMonth.shortMonthLabel)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(activeMonth.formattedSpend) · \(activeMonth.formattedDistance)")
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .openDiffNumeric()
                        }
                    } else {
                        Text("Combined Spend & Distance by Month")
                            .font(.subheadline.weight(.medium))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Total Spend")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Chart(analytics.monthlyActivity) { item in
                            BarMark(
                                x: .value("Month", item.monthDate, unit: .month),
                                y: .value("Spend", item.totalSpendDollars)
                            )
                            .cornerRadius(5)
                            .foregroundStyle(Color.indigo.gradient)
                        }
                        .frame(height: 135)
                        .chartXSelection(value: $selectedMonthDate)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Distance Driven")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Chart(analytics.monthlyActivity) { item in
                            BarMark(
                                x: .value("Month", item.monthDate, unit: .month),
                                y: .value("Distance", item.distanceMiles)
                            )
                            .cornerRadius(5)
                            .foregroundStyle(Color.teal.gradient)
                        }
                        .frame(height: 135)
                        .chartXSelection(value: $selectedMonthDate)
                    }
                }
                .padding(.vertical, 6)
            } else {
                ContentUnavailableView(
                    "No Monthly Activity",
                    systemImage: "chart.bar",
                    description: Text("Odometer readings and expenses will appear here grouped by month.")
                )
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
        } header: {
            Text("Monthly Distance & Spend")
        } footer: {
            Text("Monthly distance is calculated from sequential odometer readings across fuel, service, mod, and odometer logs.")
        }
    }

    private func color(for category: OwnershipCostCategory) -> Color {
        switch category {
        case .fuel:
            return .blue
        case .service:
            return .orange
        case .modifications:
            return .purple
        }
    }

    private func closestMonthBucket(
        to targetDate: Date?,
        in buckets: [PreparedMonthlyVehicleActivity]
    ) -> PreparedMonthlyVehicleActivity? {
        guard let targetDate else { return nil }
        return buckets.min {
            abs($0.monthDate.timeIntervalSince(targetDate)) < abs($1.monthDate.timeIntervalSince(targetDate))
        }
    }
}
