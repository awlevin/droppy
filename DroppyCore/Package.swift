// swift-tools-version:5.9
import PackageDescription

// DroppyCore holds all of Droppy's platform-independent logic (geo math, coverage
// model, dead-zone detection, alert planning, probe scheduling). DroppyStore is the
// SQLite persistence layer. Both build on Linux, so they can be tested off a Mac.
let package = Package(
    name: "DroppyCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DroppyCore", targets: ["DroppyCore"]),
        .library(name: "DroppyStore", targets: ["DroppyStore"]),
    ],
    targets: [
        // On Apple platforms SQLite comes from the SDK (`import SQLite3`).
        // On Linux we link the system library through this shim.
        .systemLibrary(
            name: "CSQLite",
            path: "Sources/CSQLite",
            providers: [.apt(["libsqlite3-dev"])]
        ),
        .target(name: "DroppyCore"),
        .target(
            name: "DroppyStore",
            dependencies: [
                "DroppyCore",
                .target(name: "CSQLite", condition: .when(platforms: [.linux])),
            ]
        ),
        .testTarget(name: "DroppyCoreTests", dependencies: ["DroppyCore", "DroppyStore"]),
    ]
)
