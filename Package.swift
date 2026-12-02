// swift-tools-version:5.9
// Used only to build and unit-test the platform-independent core (Redline/Core) on macOS or Linux.
// The iOS app itself is generated from project.yml (XcodeGen).
import PackageDescription

let package = Package(
    name: "RedlineCore",
    // async/await, Task.sleep and JSONEncoder.withoutEscapingSlashes need macOS 10.15+;
    // without this SwiftPM defaults to an older macOS and the core fails to compile there.
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [.library(name: "RedlineCore", targets: ["RedlineCore"])],
    targets: [
        .target(name: "RedlineCore", path: "Redline/Core"),
        .testTarget(name: "RedlineCoreTests", dependencies: ["RedlineCore"], path: "Tests/RedlineCoreTests"),
    ],
    swiftLanguageVersions: [.v5]
)
