// swift-tools-version: 6.0
import PackageDescription

// Pass the merge option through the compiler driver on both SwiftPM and Xcode builds.
let sparkleLinkerSettings: [LinkerSetting] = Context.environment["KYOMEI_MERGE_SPARKLE"] == "1"
    ? [.unsafeFlags(["-Xlinker", "-merge_framework", "-Xlinker", "Sparkle"])] : []

let package = Package(
    name: "SoundcoreMac",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SoundcoreMac", targets: ["SoundcoreMac"]),
        .executable(name: "SoundcoreWidget", targets: ["SoundcoreWidget"]),
        .library(name: "SoundcoreKit", targets: ["SoundcoreKit"]),
    ],
    targets: [
        // Pure protocol layer: framing, per-model parsing, packet builders. No Bluetooth, no UI.
        .target(name: "SoundcoreKit"),
        // Native macOS app: IOBluetooth RFCOMM transport + SwiftUI.
        .executableTarget(
            name: "SoundcoreMac",
            dependencies: ["SoundcoreKit"],
            resources: [.process("Resources")],
            linkerSettings: [
                .linkedFramework("IOBluetooth"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("WidgetKit"),
            ] + sparkleLinkerSettings
        ),
        // Desktop widget, packaged as an app extension inside the app bundle by scripts/build-app.sh.
        .executableTarget(
            name: "SoundcoreWidget",
            dependencies: ["SoundcoreKit"],
            resources: [.process("Resources")],
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [
                .linkedFramework("WidgetKit"),
                // App extensions start in NSExtensionMain, which registers the extension type before
                // handing over to the WidgetBundle; a plain `main` crashes in ExtensionFoundation.
                .unsafeFlags(["-Xlinker", "-application_extension", "-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"]),
            ]
        ),
        .testTarget(name: "SoundcoreKitTests", dependencies: ["SoundcoreKit"]),
        .testTarget(name: "SoundcoreMacTests", dependencies: ["SoundcoreMac", "SoundcoreKit"]),
    ]
)
