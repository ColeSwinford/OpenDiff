import SwiftUI

@main
struct OpenDiffApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = OpenDiffStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .task {
                    await store.bootstrap()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        Task {
                            await store.reloadFromExternalChange()
                        }
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: OpenDiffStore.databaseDidChangeNotification)
                ) { _ in
                    Task {
                        await store.reloadFromExternalChange()
                    }
                }
        }
    }
}
