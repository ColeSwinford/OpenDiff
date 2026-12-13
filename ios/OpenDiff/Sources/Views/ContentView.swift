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

    private var selectedVehicleBinding: Binding<Int64?> {
        Binding(
            get: { store.selectedVehicleId },
            set: { newValue in
                guard let newValue, newValue != store.selectedVehicleId else { return }
                OpenDiffHaptics.selection()
                Task {
                    await store.selectVehicle(newValue)
                }
            }
        )
    }

    var body: some View {
        if !store.vehicles.isEmpty {
            Menu {
                Picker("Select Vehicle", selection: selectedVehicleBinding) {
                    ForEach(store.vehicles, id: \.id) { vehicle in
                        let title = Formatting.vehicleTitle(vehicle)
                        if let iconImage = VehicleMenuIconRenderer.renderIcon(
                            for: vehicle,
                            size: 22,
                            colorScheme: colorScheme,
                            displayScale: displayScale
                        ) {
                            Label {
                                Text(title)
                            } icon: {
                                Image(uiImage: iconImage)
                                    .renderingMode(.original)
                            }
                            .tag(Optional(vehicle.id))
                        } else {
                            Label(title, systemImage: "car.side.fill")
                                .tag(Optional(vehicle.id))
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if let selected = store.selectedVehicle {
                        if let iconImage = VehicleMenuIconRenderer.renderIcon(
                            for: selected,
                            size: 22,
                            colorScheme: colorScheme,
                            displayScale: displayScale
                        ) {
                            Image(uiImage: iconImage)
                                .renderingMode(.original)
                        } else {
                            VehicleAvatarView(icon: selected.icon, colorHex: selected.colorHex, size: 22)
                        }
                    }
                    Text(store.selectedVehicle.map(Formatting.vehicleTitle) ?? "Select Vehicle")
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                }
            }
        }
    }
}
