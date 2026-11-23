// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "YpsoKitUI",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        // The screens, and the one protocol the app adapter has to satisfy to
        // drive them. No `PumpManagerUI` conformance lives here: that is the
        // adapter's, and this package deliberately does not depend on LoopKit.
        .library(name: "YpsoKitUI", targets: ["YpsoKitUI"])
    ],
    dependencies: [
        // The host runtime and the driver lookup. Relative path: both are
        // local to this checkout and published nowhere.
        .package(path: "../PumpHostKit")
    ],
    targets: [
        .target(
            name: "YpsoKitUI",
            dependencies: [
                .product(name: "PumpHostKit", package: "PumpHostKit"),
                .product(name: "YpsoKit", package: "PumpHostKit")
            ],
            resources: [
                .process("Localization/Localizable.xcstrings"),
                .process("Resources/Assets.xcassets")
            ],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "YpsoKitUITests",
            dependencies: ["YpsoKitUI"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
