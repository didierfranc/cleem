// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Cleem",
    platforms: [.macOS(.v15), .iOS(.v18)],
    products: [.library(name: "AirzoneKit", targets: ["AirzoneKit"])],
    targets: [
        .target(name: "AirzoneKit"),
        .executableTarget(name: "Cleem", dependencies: ["AirzoneKit"]),
        .testTarget(name: "AirzoneKitTests", dependencies: ["AirzoneKit"]),
    ],
    swiftLanguageModes: [.v5]
)
