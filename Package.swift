// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TRSDisk",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DiskKit", targets: ["DiskKit"]),
        .executable(name: "TRSDisk", targets: ["TRSDisk"]),
        .executable(name: "dmktool", targets: ["dmktool"]),
    ],
    targets: [
        // Disk image formats (DMK, JV3) and the LS-DOS 6 / LDOS file system
        .target(name: "DiskKit"),
        // The SwiftUI application
        .executableTarget(name: "TRSDisk", dependencies: ["DiskKit"]),
        // Command line front end, handy for scripts and for testing
        .executableTarget(name: "dmktool", dependencies: ["DiskKit"]),
        // Tests: swift run diskkit-tests
        .executableTarget(name: "diskkit-tests", dependencies: ["DiskKit"]),
    ]
)
