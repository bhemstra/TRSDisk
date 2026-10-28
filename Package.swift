// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "TRSDisk",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "DiskKit", targets: ["DiskKit"]),
        .executable(name: "TRSDisk", targets: ["TRSDisk"]),
        .executable(name: "dmktool", targets: ["dmktool"]),
        .executable(name: "dmkfs", targets: ["dmkfs"]),
    ],
    targets: [
        // Disk image formats (DMK, JV3) and the LS-DOS 6 / LDOS file system
        .target(name: "DiskKit"),
        // The SwiftUI application
        .executableTarget(name: "TRSDisk", dependencies: ["DiskKit"]),
        // Command line front end, handy for scripts and for testing
        .executableTarget(name: "dmktool", dependencies: ["DiskKit"]),
        // FUSE-T headers and library (installed in /Library/Frameworks and
        // /usr/local/lib by the FUSE-T package)
        .target(name: "CFuseT",
                cSettings: [.unsafeFlags(["-I/Library/Frameworks/fuse_t.framework/Headers"])],
                linkerSettings: [.linkedLibrary("fuse-t"),
                                 .unsafeFlags(["-L/usr/local/lib",
                                               "-Xlinker", "-rpath", "-Xlinker", "/usr/local/lib"])]),
        // Mounts a disk image as a volume: dmkfs IMAGE MOUNTPOINT
        .executableTarget(name: "dmkfs", dependencies: ["DiskKit", "CFuseT"],
                          swiftSettings: [.unsafeFlags(["-Xcc",
                                                        "-I/Library/Frameworks/fuse_t.framework/Headers"])]),
        // Tests: swift run diskkit-tests
        .executableTarget(name: "diskkit-tests", dependencies: ["DiskKit"]),
    ]
)
