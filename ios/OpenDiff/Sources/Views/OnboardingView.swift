import OpenDiffKit
import SwiftUI
import UniformTypeIdentifiers

struct OnboardingView: View {
    enum Step {
        case welcome
        case setup
    }

    enum CompletionDestination {
        case maintenance
        case fuel
        case logs
        case garage
    }

    @EnvironmentObject private var store: OpenDiffStore
    @Environment(\.colorScheme) private var colorScheme

    let onComplete: (CompletionDestination) -> Void

    @State private var step: Step = .welcome
    @State private var isShowingImportOptions = false
    @State private var isShowingWelcomeJsonImporter = false
    @State private var isShowingJsonImporter = false
    @State private var isShowingCsvImporter = false
    @State private var isImporting = false
    @State private var pendingImportVehicleId: Int64?
    @State private var importNotice: String?
    @State private var welcomeError: String?
    @State private var setupError: String?

    private var welcomeBackgroundColor: Color {
        colorScheme == .dark
            ? Color.black
            : Color(red: 245.0 / 255.0, green: 243.0 / 255.0, blue: 238.0 / 255.0)
    }

    private var heroBadgeSurfaceColor: Color {
        colorScheme == .dark
            ? Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 20.0 / 255.0)
            : Color(red: 245.0 / 255.0, green: 243.0 / 255.0, blue: 238.0 / 255.0)
    }

    private var heroBadgeBorderColor: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.14)
            : Color.black.opacity(0.08)
    }

    var body: some View {
        NavigationStack {
            Group {
                if step == .welcome {
                    ZStack {
                        welcomeBackgroundColor
                            .ignoresSafeArea()
                        welcomeScreen
                    }
                    .transition(.opacity)
                } else {
                    AddVehicleSetupForm(
                        isOnboarding: true,
                        pendingCreatedVehicleId: $pendingImportVehicleId,
                        externalNotice: importNotice,
                        externalError: setupError,
                        onClearExternalMessages: {
                            setupError = nil
                        },
                        onCancel: {
                            setupError = nil
                            step = .welcome
                        },
                        onSkip: {
                            onComplete(.garage)
                        },
                        onCompleted: { _, hasEnabledRules in
                            onComplete(hasEnabledRules ? .maintenance : .fuel)
                        }
                    ) { prepareInput in
                        Section {
                            Button {
                                setupError = nil
                                isShowingJsonImporter = true
                            } label: {
                                Label("Restore OpenDiff JSON Backup", systemImage: "arrow.clockwise.icloud")
                            }
                            .disabled(isImporting)
                            .fileImporter(
                                isPresented: $isShowingJsonImporter,
                                allowedContentTypes: [.json],
                                allowsMultipleSelection: false
                            ) { result in
                                handleJsonImport(result, isWelcome: false)
                            }

                            Button {
                                setupError = nil
                                prepareForCsvImport(prepareInput: prepareInput)
                            } label: {
                                Label("Import LubeLogger CSV Files", systemImage: "square.and.arrow.down")
                            }
                            .disabled(isImporting)
                            .fileImporter(
                                isPresented: $isShowingCsvImporter,
                                allowedContentTypes: [.commaSeparatedText, .plainText],
                                allowsMultipleSelection: true
                            ) { result in
                                handleCsvImport(result, prepareInput: prepareInput)
                            }
                        } header: {
                            Text("Import Existing Records")
                        }
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .toolbar(step == .welcome ? .hidden : .visible, for: .navigationBar)
            .animation(.easeInOut(duration: 0.25), value: step)
        }
    }

    private var welcomeScreen: some View {
        let heroBadgeSize: CGFloat = 128
        let heroCornerRadius = heroBadgeSize * 0.225

        return VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 22) {
                ZStack {
                    RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous)
                        .fill(heroBadgeSurfaceColor)

                    DifferentialMarkView(size: 54)

                    RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous)
                        .strokeBorder(heroBadgeBorderColor, lineWidth: 1)
                }
                .frame(width: heroBadgeSize, height: heroBadgeSize)
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.06),
                    radius: 14,
                    x: 0,
                    y: 6
                )

                VStack(spacing: 8) {
                    Text("OpenDiff")
                        .font(.system(size: 38, weight: .bold, design: .default))
                        .foregroundStyle(.primary)

                    Text("Keep track of scheduled maintenance, service history, and more.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }

                if let welcomeError {
                    Text(welcomeError)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }

            Spacer()

            VStack(spacing: 14) {
                Button {
                    OpenDiffHaptics.impact(.medium)
                    welcomeError = nil
                    setupError = nil
                    step = .setup
                } label: {
                    Text("Add Vehicle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(isImporting)

                Button {
                    OpenDiffHaptics.selection()
                    welcomeError = nil
                    isShowingImportOptions = true
                } label: {
                    Text("Import Backup or CSV")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isImporting)
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 24)
        .confirmationDialog(
            "Import Backup or CSV",
            isPresented: $isShowingImportOptions,
            titleVisibility: .visible
        ) {
            Button("Restore OpenDiff JSON Backup") {
                isShowingWelcomeJsonImporter = true
            }
            Button("Import LubeLogger CSV Files") {
                importNotice = "Enter Make and Model below, then choose your LubeLogger CSV files."
                step = .setup
            }
            Button("Cancel", role: .cancel) {}
        }
        .fileImporter(
            isPresented: $isShowingWelcomeJsonImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            handleJsonImport(result, isWelcome: true)
        }
    }

    private func prepareForCsvImport(prepareInput: () -> VehicleSetupInput?) {
        setupError = nil
        if pendingImportVehicleId == nil && store.vehicles.isEmpty {
            guard prepareInput() != nil else { return }
        }
        isShowingCsvImporter = true
    }

    private func handleJsonImport(_ result: Result<[URL], Error>, isWelcome: Bool) {
        welcomeError = nil
        setupError = nil
        switch result {
        case let .success(urls):
            guard !isImporting, let url = urls.first else { return }
            isImporting = true
            Task { @MainActor in
                defer { isImporting = false }
                do {
                    let summary = try await store.importVehicleJson(fileURL: url)
                    OpenDiffHaptics.success()
                    if summary.importedFuelEntries > 0 {
                        onComplete(.fuel)
                    } else if summary.importedMaintenanceRules > 0 {
                        onComplete(.maintenance)
                    } else {
                        onComplete(.logs)
                    }
                } catch {
                    let message = store.describeError(error)
                    if isWelcome {
                        welcomeError = message
                    } else {
                        setupError = message
                    }
                    OpenDiffHaptics.error()
                }
            }
        case let .failure(error):
            let message = store.describeError(error)
            if isWelcome {
                welcomeError = message
            } else {
                setupError = message
            }
            OpenDiffHaptics.error()
        }
    }

    private func handleCsvImport(
        _ result: Result<[URL], Error>,
        prepareInput: () -> VehicleSetupInput?
    ) {
        setupError = nil
        switch result {
        case let .success(urls):
            guard !isImporting, !urls.isEmpty else { return }

            let existingTargetId = pendingImportVehicleId ?? store.selectedVehicleId
            let setupInput: VehicleSetupInput?
            if existingTargetId == nil {
                guard let prepared = prepareInput() else { return }
                setupInput = prepared
            } else {
                setupInput = nil
            }

            isImporting = true
            Task { @MainActor in
                defer { isImporting = false }
                do {
                    let targetVehicleId: Int64
                    var createdRemindersEnabled = false

                    if let existingTargetId {
                        targetVehicleId = existingTargetId
                    } else if let setupInput {
                        let created = try await store.createVehicleWithOnboardingSetup(
                            setupInput.newVehicle,
                            initialOdometer: setupInput.initialOdometer,
                            baselineDrafts: setupInput.baselineDrafts
                        )
                        pendingImportVehicleId = created.id
                        targetVehicleId = created.id
                        createdRemindersEnabled = setupInput.baselineDrafts.contains {
                            $0.isEnabled && $0.notificationsEnabled
                        }
                    } else {
                        return
                    }

                    var totalImported: UInt64 = 0
                    var totalSkipped: UInt64 = 0
                    var sawFuel = false
                    var sawRules = false

                    for url in urls {
                        let summary = try await store.importLubeLoggerCsvFile(
                            vehicleId: targetVehicleId,
                            fileURL: url,
                            kindOverride: nil
                        )
                        totalImported += UInt64(summary.importedCount)
                        totalSkipped += UInt64(summary.skippedDuplicates)
                        if summary.kind == .fuel {
                            sawFuel = true
                        } else if summary.kind == .rule {
                            sawRules = true
                        }
                    }

                    importNotice = "Imported \(totalImported) record(s) across \(urls.count) CSV file(s) (\(totalSkipped) duplicate(s) skipped)."
                    OpenDiffHaptics.success()

                    if totalImported > 0 {
                        let destination: CompletionDestination
                        if sawFuel {
                            destination = .fuel
                        } else if sawRules {
                            destination = .maintenance
                        } else {
                            destination = .logs
                        }
                        if createdRemindersEnabled {
                            _ = await MaintenanceNotificationScheduler.shared.requestPermissionIfNeeded()
                            await store.syncNotificationsAfterPermissionChange()
                        }
                        onComplete(destination)
                    }
                } catch {
                    setupError = store.describeError(error)
                    OpenDiffHaptics.error()
                }
            }
        case let .failure(error):
            setupError = store.describeError(error)
            OpenDiffHaptics.error()
        }
    }
}
