// swift-tools-version: 5.9
import PackageDescription

#if os(Windows) || os(Linux)
import Foundation

private let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
private let targetDir: URL = {
    if let envDir = ProcessInfo.processInfo.environment["CARGO_TARGET_DIR"], !envDir.isEmpty {
        return URL(fileURLWithPath: envDir, isDirectory: true)
    }
    return packageRoot
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("target", isDirectory: true)
}()
private let debugDirURL = targetDir.appendingPathComponent("debug", isDirectory: true)
#if os(Windows)
private let ffiImportLibURL = debugDirURL
    .appendingPathComponent("opendiff_ffi.dll.lib", isDirectory: false)
private let ffiImportLibPath = ffiImportLibURL.withUnsafeFileSystemRepresentation { cString in
    cString.map { String(cString: $0) }
} ?? ffiImportLibURL.path
private let ffiLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(["-Xlinker", ffiImportLibPath]),
]
#else
private let debugDirPath = debugDirURL.withUnsafeFileSystemRepresentation { cString in
    cString.map { String(cString: $0) }
} ?? debugDirURL.path
private let ffiLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-L\(debugDirPath)",
        "-lopendiff_ffi",
        "-Xlinker", "-rpath",
        "-Xlinker", debugDirPath,
    ]),
]
#endif

private let ffiTarget: Target = .target(
    name: "OpenDiffFFI",
    path: "Sources/OpenDiffFFI",
    publicHeadersPath: ".",
    linkerSettings: ffiLinkerSettings
)
#else
private let ffiTarget: Target = .binaryTarget(
    name: "OpenDiffFFI",
    path: "Frameworks/OpenDiffFFI.xcframework"
)
#endif

let package = Package(
    name: "OpenDiffKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "OpenDiffKit",
            targets: ["OpenDiffKit"]
        ),
    ],
    targets: [
        ffiTarget,
        .target(
            name: "OpenDiffKit",
            dependencies: ["OpenDiffFFI"],
            path: "Sources/OpenDiffKit"
        ),
        .testTarget(
            name: "OpenDiffKitTests",
            dependencies: ["OpenDiffKit"],
            path: "Tests/OpenDiffKitTests"
        ),
    ]
)
