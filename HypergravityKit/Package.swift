// swift-tools-version: 6.2

import PackageDescription

// アプリのコードはほぼすべてこのパッケージにあるため、ここが言語モードと並行性設定の正となる。
// Xcode の Approachable Concurrency（Swift 5 モード）と同じ upcoming features を有効にする。
let commonSwiftSettings: [SwiftSetting] = [
    .swiftLanguageMode(.v5),
    .enableUpcomingFeature("MemberImportVisibility"),
    .enableUpcomingFeature("DisableOutwardActorInference"),
    .enableUpcomingFeature("GlobalActorIsolatedTypesUsability"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("InferSendableFromCaptures"),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
]

let package = Package(
    name: "HypergravityKit",
    platforms: [.macOS("26.7")],
    products: [
        .library(name: "HypergravityKit", targets: ["HypergravityKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.0"),
    ],
    targets: [
        .target(
            name: "HypergravityKit",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: commonSwiftSettings + [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(
            name: "HypergravityKitTests",
            dependencies: ["HypergravityKit"],
            swiftSettings: commonSwiftSettings
        ),
    ]
)
