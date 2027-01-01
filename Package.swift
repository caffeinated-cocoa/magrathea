// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MagratheaKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "MagratheaKit", targets: ["MagratheaKit"])],
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git", from: "7.8.0")],
    targets: [
        .target(name: "MagratheaKit", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(name: "MagratheaKitTests", dependencies: ["MagratheaKit"])
    ] + macTests,
    swiftLanguageModes: [.v5]
)

// Compile the same sources as the Mac app, but without its entry point or bundled resources.
var macTests: [Target] {
#if os(macOS)
    [
        .target(name: "MagratheaAppLogic", dependencies: ["MagratheaKit"], path: "App",
                exclude: ["MagratheaApp.swift", "Assets.xcassets", "Cities", "Cities.json",
                          "Landmarks.json", "LandmarkNames.json", "Magrathea-2007.pdf", "OriginalMagrathea.png"],
                 resources: [.copy("Zones.bin"), .copy("PlaceNames.bin")]),
        .testTarget(name: "MagratheaAppTests", dependencies: ["MagratheaAppLogic", "MagratheaKit"])
    ]
#else
    []
#endif
}
