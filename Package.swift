// swift-tools-version:5.5
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "FitFileParser",
    platforms: [
            .macOS(.v10_14), .iOS(.v11)
    ],
    products: [
        // Products define the executables and libraries a package produces, and make them visible to other packages.
        .library(
            name: "FitFileParser",
            targets: ["FitFileParser"]),
        .library(
            name: "BestEfforts",
            targets: ["BestEfforts"]),
        .executable(
            name: "fitjson",
            targets: ["fitjson"]),
    ],
    dependencies: [
        // No dependencies on purpose: the library and fitjson must build anywhere Swift does.
    ],
    targets: [
        // Targets are the basic building blocks of a package. A target can define a module or a test suite.
        // Targets can depend on other targets in this package, and on products in packages this package depends on.
        .target(
            name: "FitFileParserC",
            dependencies: []),
        .target(
            name: "FitFileParser",
            dependencies: ["FitFileParserC"]),
        // Best power, heart rate, pace and climb rate of an activity, by the definition of connectstats_server.
        .target(
            name: "BestEfforts",
            dependencies: ["FitFileParser"]),
        // JSON output shared by fitjson and the golden tests. Not a product: internal to the package.
        .target(
            name: "FitJSONCore",
            dependencies: ["FitFileParser", "BestEfforts"]),
        .executableTarget(
            name: "fitjson",
            dependencies: ["FitFileParser", "FitJSONCore"]),
        .testTarget(
            name: "FitFileParserSwiftTests",
            dependencies: ["FitFileParser", "FitJSONCore"],
            exclude: [ "samples", "golden" ]
        ),
        .testTarget(
            name: "BestEffortsTests",
            dependencies: ["BestEfforts", "FitFileParser", "FitJSONCore"],
            exclude: [ "cases" ]
        )

    ]
)
