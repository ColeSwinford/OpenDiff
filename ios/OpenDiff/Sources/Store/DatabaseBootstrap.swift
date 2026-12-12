import Foundation

enum DatabaseStorageLocation: String, Sendable, Equatable {
    case iCloudDocuments = "iCloud Documents"
    case localApplicationSupport = "Local Application Support"
}

struct DatabaseLocation: Sendable, Equatable {
    let url: URL
    let storageLocation: DatabaseStorageLocation
}

enum DatabaseBootstrap {
    static let databaseFilename = "opendiff.sqlite"
    static let localDirectoryName = "OpenDiff"

    /// Resolves the single-file SQLite path in the user's iCloud Ubiquity container's `Documents/`
    /// folder, falling back cleanly to `Application Support/OpenDiff/opendiff.sqlite` when iCloud
    /// is unavailable or when running in the Simulator.
    static func resolveDatabaseLocation(fileManager: FileManager = .default) throws -> DatabaseLocation {
        if let ubiquityContainerURL = fileManager.url(forUbiquityContainerIdentifier: nil) {
            let documentsURL = ubiquityContainerURL.appendingPathComponent("Documents", isDirectory: true)
            do {
                try fileManager.createDirectory(at: documentsURL, withIntermediateDirectories: true)
                return DatabaseLocation(
                    url: documentsURL.appendingPathComponent(databaseFilename, isDirectory: false),
                    storageLocation: .iCloudDocuments
                )
            } catch {
                // Fall back to local Application Support if creating the iCloud Documents folder fails.
            }
        }

        let appSupportURL = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let localDir = appSupportURL.appendingPathComponent(localDirectoryName, isDirectory: true)
        try fileManager.createDirectory(at: localDir, withIntermediateDirectories: true)
        return DatabaseLocation(
            url: localDir.appendingPathComponent(databaseFilename, isDirectory: false),
            storageLocation: .localApplicationSupport
        )
    }
}
