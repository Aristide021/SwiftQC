// swift-tools-version:6.0
import PackageDescription

// SwiftQC 2.0.0 - Major release with breaking changes
//
// BREAKING CHANGES:
// - Platform minimums raised to macOS 15+, iOS 18+, tvOS 18+, watchOS 11+
// - Removed swift-atomics dependency in favor of built-in atomics
// - Removed swift-gen dependency — Gen is now vendored and extended within SwiftQC
// - Removed swift-testing dependency — Swift Testing is now bundled with Swift 6 toolchain
// - ParallelModel now requires defaultResponse(for:state:) method
// - Parallel testing overload now returns TestResult instead of Bool
// - DefaultableResponse protocol removed
//
// MIGRATION:
// 1. Update deployment targets to minimum required versions
// 2. Replace any uses of swift-atomics with Synchronization.Atomic
// 3. Remove any explicit `import Gen` — Gen types are now available via `import SwiftQC`
// 4. Remove any explicit swift-testing package dependency — Testing is now bundled
// 5. Add defaultResponse implementation to ParallelModel conformances
// 6. Update parallel test assertions to handle TestResult return type

let package = Package(
  name: "SwiftQC",
  platforms: [
    .macOS(.v14),
    .iOS(.v17),
    .tvOS(.v17),
    .watchOS(.v10),
  ],
  products: [
    .library(
      name: "SwiftQC",
      targets: ["SwiftQC"]
    ),
    .executable(
      name: "SwiftQCCLI",
      targets: ["SwiftQCCLI"]
    ),
  ],
  dependencies: [
    .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.0.0"),
    .package(url: "https://github.com/apple/swift-docc-plugin", from: "1.0.0"),
  ],
  targets: [
    .target(
      name: "SwiftQC",
      dependencies: [],
      path: "Sources/SwiftQC"
    ),
    .executableTarget(
      name: "SwiftQCCLI",
      dependencies: [
        "SwiftQC",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
      ],
      path: "Sources/SwiftQCCLI"
    ),
    .testTarget(
      name: "SwiftQCTests",
      dependencies: ["SwiftQC"],
      path: "Tests/SwiftQCTests"
    ),
    .testTarget(
      name: "SwiftQCIntegrationTests",
      dependencies: ["SwiftQC"],
      path: "Tests/SwiftQCIntegrationTests"
    ),
  ]
)
