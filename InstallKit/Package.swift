// swift-tools-version: 5.9
//
// What ram 6itoon installs apps with. RamKit.xcframework is built from
// engine/ by build-engine.sh; run that once before opening the project.

import PackageDescription

let package = Package(
    name: "InstallKit",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "InstallKit", targets: ["InstallKit"])
    ],
    dependencies: [
        // The same package, and range, StosSign asks for.
        .package(url: "https://github.com/krzyzanowskim/OpenSSL", from: "3.3.3001")
    ],
    targets: [
        .binaryTarget(name: "RamKit", path: "RamKit.xcframework"),
        .target(
            name: "CSigner",
            dependencies: [.product(name: "OpenSSL", package: "OpenSSL")],
            cSettings: [.headerSearchPath("."), .headerSearchPath("zsign"), .headerSearchPath("zsign/common")],
            cxxSettings: [.headerSearchPath("."), .headerSearchPath("zsign"), .headerSearchPath("zsign/common")],
            linkerSettings: [.linkedLibrary("z")]
        ),
        .target(
            name: "InstallKit",
            dependencies: ["RamKit", "CSigner"],
            linkerSettings: [.linkedFramework("Security"), .linkedFramework("SystemConfiguration")]
        )
    ],
    cxxLanguageStandard: .cxx17
)
