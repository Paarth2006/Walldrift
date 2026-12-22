// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "WalldriftCore",
    platforms: [.macOS("27.0")],
    products: [.library(name: "WalldriftCore", targets: ["WalldriftCore"])],
    targets: [
        .target(name: "WalldriftCore"),
        .testTarget(name: "WalldriftCoreTests", dependencies: ["WalldriftCore"]),
    ],
    swiftLanguageModes: [.v6]
)
