// swift-tools-version: 5.9
// Shared, platform-neutral code for Vektor (iOS 17.2+ / watchOS 10.2+).

import PackageDescription

let package = Package(
  name: "VektorCore",
  platforms: [
    .iOS(.v17),
    .watchOS(.v10),
  ],
  products: [
    .library(name: "VektorCore", targets: ["VektorCore"])
  ],
  dependencies: [
    .package(path: "../SwiftUIMath")
  ],
  targets: [
    .target(
      name: "VektorCore",
      dependencies: [
        .product(name: "SwiftUIMath", package: "SwiftUIMath")
      ],
      path: "Sources/VektorCore"
    ),
    .testTarget(
      name: "VektorCoreTests",
      dependencies: ["VektorCore"],
      path: "Tests/VektorCoreTests"
    )
  ]
)
