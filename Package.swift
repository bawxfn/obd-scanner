// swift-tools-version:5.9
// Used only to build and unit-test the platform-independent core (Redline/Core) on macOS or Linux.
// The iOS app itself is generated from project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "RedlineCore",
    products: [.library(name: "RedlineCore", targets: ["RedlineCore"])],
    targets: [
        .target(name: "RedlineCore", path: "Redline/Core"),
        .testTarget(name: "RedlineCoreTests", dependencies: ["RedlineCore"], path: "Tests/RedlineCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
