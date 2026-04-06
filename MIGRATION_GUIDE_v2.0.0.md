# SwiftQC 2.0.0 Migration Guide

SwiftQC 2.0 is a significant overhaul. Most of the changes are either additive or internal — the breaking surface is small and mechanical to fix.

---

## Platform Requirements

| Platform | 1.0 | 2.0 |
|----------|-----|-----|
| macOS | 12.0+ | **14.0+** |
| iOS | 13.0+ | **17.0+** |
| tvOS | 13.0+ | **17.0+** |
| watchOS | 6.0+ | **10.0+** |
| Linux | — | **Swift 6.1+** |

Update your deployment targets in Xcode or `Package.swift` accordingly.

---

## Dependency Changes

### Removed

| Package | Replaced by |
|---------|-------------|
| `swift-gen` | Gen is now vendored inside SwiftQC |
| `swift-atomics` | Internal synchronization (no public API change) |
| `swift-testing` package | Swift Testing ships with Swift 6 toolchain |

### What this means for your code

**Remove any explicit `import Gen`.** All `Gen` types (`Gen`, `zip`, `Xoshiro`, etc.) are now available directly via `import SwiftQC`.

If you referenced `swift-atomics` directly in your own code, that is unrelated to SwiftQC and unaffected by this change.

---

## Parallel Testing API Changes

### `DefaultableResponse` protocol removed

The `DefaultableResponse` protocol no longer exists. Its purpose is now served by a required method on `ParallelModel` itself.

**Before:**
```swift
extension MyResponse: DefaultableResponse {
    static var defaultPlaceholderResponse: MyResponse { .unknown }
}
```

**After:**  
Remove the `DefaultableResponse` conformance entirely. Instead implement `defaultResponse` on your `ParallelModel`:

```swift
struct MyModel: ParallelModel {
    static func defaultResponse(for cmd: CommandVar, state: State) -> ResponseVar {
        .unknown
    }
}
```

### `ParallelModel.defaultResponse(for:state:)` is now required

Add this method to every `ParallelModel` conformance. It receives the command and current state as context so the default can be semantically meaningful rather than a blind placeholder.

### `parallel()` return type changed

The parallel runner now returns `TestResult<ParallelExecutionResult<Model>>` instead of `Bool`.

**Before:**
```swift
let passed: Bool = await parallel(...)
XCTAssertTrue(passed)
```

**After:**
```swift
let result = await parallel(...)
switch result {
case .succeeded:
    break
case .falsified(let executionResult, let error, let shrinks, let seed):
    // seed is available for exact reproduction
    throw error
}
```

---

## New in 2.0

- **Linux support** — full CI on Swift 6.1 and 6.3
- **Parallel test shrinking** — the runner now shrinks failing command sequences to a minimal counterexample
- **`FixedSeedTrait`** — pin seeds to `@Test` functions via `.fixedSeed(n)` for deterministic reproduction
- **SIMD generators** — `Gen.simd2`, `Gen.simd3`, `Gen.simd4`, `Gen.unitCircle`, `Gen.unitSphere` (arm64)
- **`Float16` `Arbitrary`** conformance (arm64)
- **Task cancellation** — `forAll` and `parallel` respect Swift cooperative cancellation
- **`CombinedShrinker`** — combine multiple shrinkers with `Shrinkers.combine([...])`

---

## Getting Help

- [Examples](Examples/) — complete runnable packages for basic, stateful, and parallel testing
- [GitHub Issues](https://github.com/Aristide021/SwiftQC/issues)
