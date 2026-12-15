// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "search-sessions",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "search-sessions", targets: ["search-sessions"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        .executableTarget(
            name: "search-sessions",
            dependencies: [
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        // End-to-end tests: they run the built binary against fake homes
        // laid out in temporary directories, with fixtures from
        // Tests/Fixtures. The dependency makes `swift test` build the binary.
        .testTarget(
            name: "SearchSessionsTests",
            dependencies: ["search-sessions"]
        ),
    ]
)
