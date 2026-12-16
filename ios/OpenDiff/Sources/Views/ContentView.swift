import OpenDiffKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: OpenDiffStore
    @AppStorage("hasDismissedOnboarding") private var hasDismissedOnboarding = false
    @State private var selectedTab = 0

    private var shouldShowOnboarding: Bool {
        store.hasCompletedBootstrap && store.vehicles.isEmpty && !hasDismissedOnboarding
    }

    private var isErrorPresented: Binding<Bool> {
        Binding(
            get: { store.errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    store.dismissError()
                }
            }
        )
    }

    var body: some View {
        Group {
            if !store.hasCompletedBootstrap {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Loading Garage…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else if shouldShowOnboarding {
                OnboardingView { destination in
                    hasDismissedOnboarding = true
                    switch destination {
                    case .maintenance:
                        selectedTab = 0
                    case .fuel:
                        selectedTab = 1
                    case .logs:
                        selectedTab = 2
                    case .garage:
                        selectedTab = 4
                    }
                }
            } else {
                TabView(selection: $selectedTab) {
                    MaintenanceView(onSwitchToGarage: { selectedTab = 4 })
                        .tabItem {
                            Label("Maintenance", systemImage: "wrench.and.screwdriver")
                        }
                        .tag(0)

                    FuelView(onSwitchToGarage: { selectedTab = 4 })
                        .tabItem {
                            Label("Fuel", systemImage: "fuelpump")
                        }
                        .tag(1)

                    LogsView(onSwitchToGarage: { selectedTab = 4 })
                        .tabItem {
                            Label("Logs", systemImage: "list.bullet.clipboard")
                        }
                        .tag(2)

                    ModsView(onSwitchToGarage: { selectedTab = 4 })
                        .tabItem {
                            Label("Mods", systemImage: "gearshape.2")
                        }
                        .tag(3)

                    GarageView()
                        .tabItem {
                            Label("Garage", systemImage: "car.2")
                        }
                        .tag(4)
                }
            }
        }
        .openDiffDismissKeyboardOnTap()
        .onChange(of: store.vehicles.count) { _, count in
            if count > 0 && !hasDismissedOnboarding {
                hasDismissedOnboarding = true
            }
        }
        .alert("OpenDiff Error", isPresented: isErrorPresented) {
            Button("OK", role: .cancel) {
                store.dismissError()
            }
        } message: {
            Text(store.errorMessage ?? "An unknown error occurred.")
        }
    }
}

struct VehiclePickerMenu: View {
    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        if !store.preparedGarageVehicles.isEmpty {
            let selectedRow = store.preparedGarageVehicles.first { $0.isSelected }
            Menu {
                ForEach(store.preparedGarageVehicles) { row in
                    Toggle(
                        isOn: Binding(
                            get: { row.isSelected },
                            set: { isOn in
                                guard isOn, row.id != store.selectedVehicleId else { return }
                                OpenDiffHaptics.selection()
                                Task {
                                    await store.selectVehicle(row.id)
                                }
                            }
                        )
                    ) {
                        Text(row.menuTitle)
                        if let subtitleText = row.subtitleText {
                            Text(subtitleText)
                        }
                        if let vehicle = store.vehicle(id: row.id),
                           let iconImage = VehicleMenuIconRenderer.renderIcon(
                               for: vehicle,
                               size: 22,
                               colorScheme: colorScheme,
                               displayScale: displayScale
                           ) {
                            Image(uiImage: iconImage)
                                .renderingMode(.original)
                        } else {
                            Image(systemName: "car.side.fill")
                        }
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: 6) {
                    if let selectedRow {
                        VehicleAvatarView(icon: selectedRow.icon, colorHex: selectedRow.colorHex, size: 22)
                    }
                    Text(selectedRow?.menuTitle ?? "Select Vehicle")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
