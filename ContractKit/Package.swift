// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ContractKit",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "ContractKit", targets: ["ContractKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.3")
    ],
    targets: [
        .target(
            name: "ContractKit",
            dependencies: ["Yams"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ContractKitTests",
            dependencies: ["ContractKit"],
            resources: [.copy("Fixtures")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)