// swift-tools-version: 5.9
import PackageDescription

// Independent tests can run without installing or authorizing the macOS app.
let package = Package(
    name: "VoyagerOne",
    defaultLocalization: "ru",
    platforms: [.macOS("15.0")],
    targets: [
        .target(name: "VoyagerCore", path: "Sources/Shared",
                resources: [.process("ru.lproj"), .process("en.lproj")]),
        .testTarget(name: "VoyagerOneTests", dependencies: ["VoyagerCore"], path: "Tests")
    ]
)
