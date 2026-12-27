// swift-tools-version: 6.0

// Copyright 2026 XTE Industries LLC
// SPDX-License-Identifier: FSL-1.1-MIT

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
    .target(
        name: "VaporBrowserCore",
        resources: [.copy("BuiltInCapabilities")]
    ),
    .testTarget(
        name: "VaporBrowserCoreTests",
        dependencies: ["VaporBrowserCore"]
    ),
]

#if os(macOS)
// Use the same transport sources as iPhone without resolving the app's model runtimes.
packageTargets.append(.target(name: "VaporTabLink", path: "Vendor/VaporTabLink"))
packageDependencies.append(
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.6.4")
)
packageDependencies.append(
    .package(url: "https://github.com/vaportown/vapor-ui", revision: "bc9b6d18f6dcd14fc349f7f6c470ddac3a8a972f")
)
packageProducts.append(
    .executable(
        name: "vapor-browser",
        targets: ["VaporBrowser"]
    )
)
packageTargets.append(
    .target(name: "VaporBrowserUI", dependencies: [
        "VaporBrowserCore", "VaporTabLink",
        .product(name: "VaporUITokens", package: "vapor-ui"),
        .product(name: "VaporViewport", package: "vapor-ui"),
    ], resources: [.copy("ProviderMarks")])
)
packageTargets.append(
    .testTarget(name: "VaporBrowserUITests", dependencies: ["VaporBrowserUI", "VaporBrowserCore", "VaporTabLink"])
)
// Remote view frame sources, input injection, and encoding.
// Fenced twice until the view channel, the hold, and the presence check ship:
// no product or non-test target depends on this target, and its sources compile
// only when VAPOR_REMOTE_VIEW_LAB is defined, which happens in debug builds alone.
// `scripts/check-remote-view-fence.py` fails the build check if either fence moves.
packageTargets.append(
    .target(
        name: "VaporBrowserRemoteView",
        swiftSettings: [.define("VAPOR_REMOTE_VIEW_LAB", .when(configuration: .debug))]
    )
)
packageTargets.append(
    .testTarget(
        name: "VaporBrowserRemoteViewTests",
        dependencies: ["VaporBrowserRemoteView", "VaporBrowserUI", "VaporBrowserCore", "VaporTabLink"],
        exclude: ["vlint.journeys.json"],
        resources: [.copy("ViewProbe")],
        swiftSettings: [.define("VAPOR_REMOTE_VIEW_LAB", .when(configuration: .debug))]
    )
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
