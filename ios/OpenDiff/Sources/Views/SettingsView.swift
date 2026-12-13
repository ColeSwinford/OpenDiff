import SwiftUI

struct SettingsView: View {
    @AppStorage("saveScannedPhotosToLibrary") private var saveScannedPhotosToLibrary = false

    var body: some View {
        Form {
            Section {
                Toggle("Save Snapped Photos to Library", isOn: $saveScannedPhotosToLibrary)
            } header: {
                Text("Scanner")
            } footer: {
                Text(
                    "Off by default. When enabled, photos snapped in-app are saved to your iOS Photo Library. Photos imported from Camera Roll are never duplicated."
                )
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
    }
}
