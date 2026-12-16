// swift-tools-version: 5.9
// Vendored SwiftUIMath surface for Vektor.
// Upstream: https://github.com/gonzalezreal/swiftui-math (see VENDORING.md).
// Patched for Xcode 15.2 / Swift 5.9.2: no `@Entry`, no Swift-6-only attributes.

import PackageDescription

let package = Package(
  name: "SwiftUIMath",
  platforms: [
    .iOS(.v17),
    .watchOS(.v10),
  ],
  products: [
    .library(name: "SwiftUIMath", targets: ["SwiftUIMath"])
  ],
  targets: [
    .target(
      name: "SwiftUIMath",
      path: "Sources/SwiftUIMath",
      resources: [.copy("mathFonts.bundle")]
    )
  ]
)
