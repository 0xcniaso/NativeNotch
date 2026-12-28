// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "NativeNotch",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "NativeNotch", targets: ["Notch"]),
        .executable(name: "NotchMediaHelper", targets: ["NotchMediaHelper"])
    ],
    targets: [
        .target(name: "MediaWire"),
        .executableTarget(name: "Notch", dependencies: ["MediaWire"]),
        .executableTarget(name: "NotchMediaHelper", dependencies: ["MediaWire"])
    ]
)
