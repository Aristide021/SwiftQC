// swift-tools-version:6.0
import PackageDescription

// SwiftQC 2.0.0 - Major release with breaking changes
//
// BREAKING CHANGES:
// - Platform minimums raised to macOS 14+, iOS 17+, tvOS 17+, watchOS 10+
// - Removed swift-atomics dependency in favor of NSLock-based synchronization (macOS 14 compatible)
// - Removed swift-gen dependency — Gen is now vendored and extended within SwiftQC
// - Removed swift-testing dependency — Swift Testing is now bundled with Swift 6 toolchain
// - ParallelModel now requires defaultResponse(for:state:) method
// - Parallel testing overload now returns TestResult instead of Bool
// - DefaultableResponse protocol removed
//
// MIGRATION:
// 1. Update deployment targets to minimum required versions
// 2. Replace any uses of swift-atomics with NSLock or Synchronization.Atomic (macOS 15+)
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
    .package(url: "https://github.com/swiftlang/swift-syntax.git", from: "600.0.0"),
  ],
  targets: [
    .target(
      name: "SwiftQCSanCov",
      dependencies: [],
      path: "Sources/SwiftQCSanCov",
      publicHeadersPath: "include"
    ),
    .target(
      name: "SwiftQC",
      dependencies: [.target(name: "SwiftQCSanCov")],
      path: "Sources/SwiftQC"
    ),
    .target(
      name: "SwiftQCXCTest",
      dependencies: [.target(name: "SwiftQC")],
      path: "Sources/SwiftQCXCTest"
    ),
    .target(
      name: "SwiftQCTesting",
      dependencies: [.target(name: "SwiftQC")],
      path: "Sources/SwiftQCTesting"
    ),
    .executableTarget(
      name: "SwiftQCCLI",
      dependencies: [
        "SwiftQC",
        .product(name: "ArgumentParser", package: "swift-argument-parser"),
        .product(name: "SwiftSyntax", package: "swift-syntax"),
        .product(name: "SwiftParser", package: "swift-syntax"),
      ],
      path: "Sources/SwiftQCCLI"
    ),
    .testTarget(
      name: "SwiftQCTests",
      dependencies: ["SwiftQC", "SwiftQCXCTest", "SwiftQCTesting"],
      path: "Tests/SwiftQCTests"
    ),
    .testTarget(
      name: "SwiftQCIntegrationTests",
      dependencies: ["SwiftQC", "SwiftQCTesting"],
      path: "Tests/SwiftQCIntegrationTests"
    ),
  ]
)
