// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "Skoll",
    platforms: [.macOS(.v27)],
    dependencies: [
        // Public suffix list: site names for narrow tabs and the address in the tab menu.
        .package(url: "https://github.com/ameshkov/swift-psl", "1.1.0"..<"2.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "Skoll",
            dependencies: [
                .product(name: "PublicSuffixList", package: "swift-psl"),
            ],
            path: "Sources/Skoll",
            // Skoll's own pages: copied into the app bundle by scripts/build.sh.
            exclude: ["Pages"],
            swiftSettings: [
                .swiftLanguageMode(.v6),
                .defaultIsolation(MainActor.self),
            ]
        )
    ]
)
