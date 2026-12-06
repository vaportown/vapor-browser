// swift-tools-version: 6.0

import PackageDescription

var packageDependencies: [Package.Dependency] = []
var packageProducts: [Product] = [
    .executable(name: "vapor-engram-worker", targets: ["VaporEngramWorker"]),
    .library(
        name: "VaporBrowserCore",
        targets: ["VaporBrowserCore"]
    ),
]
var packageTargets: [Target] = [
    .target(
        name: "CQuickJS",
        exclude: ["LICENSE", "UNICODE-LICENSE", "PROVENANCE.json"],
        cSettings: [.define("_GNU_SOURCE"), .define("QUICKJS_NG_BUILD")]
    ),
    .executableTarget(name: "VaporEngramWorker", dependencies: ["CQuickJS"]),
    .target(name: "VaporBrowserCore"),
    .testTarget(
        name: "VaporBrowserCoreTests",
        dependencies: ["VaporBrowserCore"]
    ),
]

#if os(macOS)
packageDependencies.append(
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.6.4")
)
packageDependencies.append(
    .package(url: "https://github.com/vaportown/vapor-mac.git", revision: "d0d3a5680f4f20ddf6b19a0d740b7986194fda8b")
)
packageProducts.append(
    .executable(
        name: "vapor-browser",
        targets: ["VaporBrowser"]
    )
)
packageTargets.append(
    .target(name: "VaporBrowserUI", dependencies: [
        "VaporBrowserCore", .product(name: "VaporUI", package: "vapor-mac"),
    ])
)
packageTargets.append(
    .testTarget(name: "VaporBrowserUITests", dependencies: ["VaporBrowserUI", "VaporBrowserCore"])
)
packageTargets.append(
    .executableTarget(
        name: "VaporBrowser",
        dependencies: [
            "VaporBrowserCore",
            "VaporBrowserUI",
            .product(name: "Sparkle", package: "Sparkle"),
        ]
    )
)
#endif

let package = Package(
    name: "vapor-browser",
    platforms: [
        .macOS(.v14),
    ],
    products: packageProducts,
    dependencies: packageDependencies,
    targets: packageTargets
)
