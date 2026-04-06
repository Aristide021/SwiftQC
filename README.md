# SwiftQC

**SwiftQC** is a property-based testing framework for Swift 6+ that automatically generates test cases, shrinks failures to minimal counterexamples, and verifies stateful and concurrent systems.

- **Zero external dependencies** — Gen, shrinkers, and Swift Testing integration are all built in
- **Linux support** — tested on Swift 6.1 and 6.3 via CI
- **Swift 6 concurrency-native** — `Sendable`-first, works with `async`/`await` and actors throughout
- **Seamless Swift Testing integration** — failures surface as native `Issue`s with source locations; `FixedSeedTrait` pins seeds for deterministic reproduction
- **XCTest compatible** — works with both Swift Testing and XCTest

## Installation

```swift
// Package.swift
.package(url: "https://github.com/Aristide021/SwiftQC.git", from: "2.0.0")
```

Or in Xcode: **File → Add Packages…** and enter the repository URL.

**Requirements**: Swift 6.0+ · macOS 14+ · iOS 17+ · tvOS 17+ · watchOS 10+ · Linux

## Quick Start

```swift
import SwiftQC
import Testing

@Test
func additionIsCommutative() async {
    await forAll("Integer addition is commutative") { (a: Int, b: Int) in
        #expect(a + b == b + a)
    }
}
```

When a property fails, SwiftQC automatically shrinks the input to the smallest value that still fails:

```
✅ Property 'Integer addition is commutative' succeeded after 100 iterations.
```

```
🔥 Minimal counterexample found: input = -1
   Error: expected -1 >= 0
```

## Property Testing

### Single input

```swift
@Test
func reversalIsInvolution() async {
    await forAll("Reversing twice returns original") { (s: String) in
        #expect(String(s.reversed().reversed()) == s)
    }
}
```

### Multiple inputs

```swift
@Test
func concatenationLength() async {
    await forAll("Concatenation length", String.self, String.self) { s1, s2 in
        #expect((s1 + s2).count == s1.count + s2.count)
    }
}
```

### Fixed seed for reproduction

```swift
// Reproduce a specific failure by pinning the seed
await forAll("My property", seed: 98765) { (n: Int) in
    #expect(n >= 0)
}
```

### Fixed seed via trait (Swift Testing)

```swift
// Applies the seed to every forAll call in this test automatically
@Test(.fixedSeed(12345))
func deterministicTest() async {
    await forAll("First property") { (n: Int) in … }
    await forAll("Second property") { (n: Int) in … }
}
```

## Custom Types

Make any type testable by conforming to `Arbitrary`:

```swift
struct Point: Arbitrary, Sendable {
    let x: Int
    let y: Int

    static var gen: Gen<Point> {
        zip(Int.gen, Int.gen).map { Point(x: $0, y: $1) }
    }

    static var shrinker: any Shrinker<Point> {
        Shrinkers.map(
            from: Shrinkers.tuple(Shrinkers.int, Shrinkers.int),
            transform: { Point(x: $0.0, y: $0.1) },
            reverse: { ($0.x, $0.y) }
        )
    }
}

@Test
func distanceIsCommutative() async {
    await forAll("Distance is symmetric") { (p1: Point, p2: Point) in
        #expect(distance(p1, p2) == distance(p2, p1))
    }
}
```

## Stateful Testing

Stateful testing verifies systems that maintain internal state. SwiftQC generates random command sequences, runs them against your real system, and checks that the actual responses match your model's predictions. When a sequence fails, it shrinks to the minimal reproducing sequence.

```swift
// 1. Define your model
struct CounterModel: StateModel {
    typealias State = Int
    typealias SUT = Counter
    typealias CommandVar = CounterCommand
    typealias ResponseVar = CounterResponse
    typealias CommandConcrete = CounterCommand
    typealias ResponseConcrete = CounterResponse
    typealias ReferenceType = Never

    static var initialState: Int { 0 }

    static func generateCommand(_ state: Int) -> Gen<CounterCommand> {
        Gen.element(of: [.increment, .decrement, .getValue])!
    }

    static func runFake(_ cmd: CounterCommand, inState state: Int) 
        -> Either<Error, (Int, CounterResponse)> 
    {
        switch cmd {
        case .increment: return .right((state + 1, .ack))
        case .decrement: return .right((state - 1, .ack))
        case .getValue:  return .right((state, .value(state)))
        }
    }

    static func runReal(_ cmd: CounterCommand, sut: Counter) 
        -> CommandMonad<CounterResponse> 
    {
        { try await sut.execute(cmd) }
    }
    // ...
}

// 2. Run it
@Test
func counterBehavesCorrectly() async {
    let result = await stateful(
        "Counter maintains consistency",
        sutFactory: { Counter() },
        modelType: CounterModel.self
    )
    guard case .succeeded = result else {
        Issue.record("Stateful test failed")
        return
    }
}
```

## Parallel Testing

Parallel testing discovers race conditions by executing commands concurrently and detecting divergences from the model's predictions.

```swift
@Test
func counterIsConcurrencySafe() async {
    let result = await parallel(
        "Counter is safe under concurrent access",
        threads: 2,
        forks: 20,
        modelType: ConcurrentCounterModel.self,
        sutFactory: { AtomicCounter() }
    ) { executionResult in
        // Assert any invariants on the execution result
        for event in executionResult.events where event.sutError != nil {
            throw event.sutError!
        }
    }
    guard case .succeeded = result else {
        Issue.record("Parallel test falsified")
        return
    }
}
```

## Built-in Arbitrary Types

SwiftQC ships conformances for a wide range of standard library and Foundation types:

| Category | Types |
|----------|-------|
| Integers | `Int`, `Int8`, `Int16`, `Int32`, `Int64`, `UInt`, `UInt8`, `UInt16`, `UInt32`, `UInt64` |
| Floats | `Float`, `Double`, `CGFloat`, `Decimal`, `Float16` (arm64) |
| Text | `String`, `Character`, `Unicode.Scalar` |
| Boolean | `Bool` |
| Collections | `Array<T>`, `Dictionary<K,V>`, `Set<T>`, `Optional<T>`, `Result<S,F>`, `ContiguousArray<T>` |
| Ranges | `Range<Int>`, `ClosedRange<Int>` |
| Foundation | `Date`, `DateComponents`, `Data`, `UUID`, `URL`, `Decimal` |
| SIMD (arm64) | via `SIMD2Arbitrary<Scalar>`, `SIMD3Arbitrary`, `SIMD4Arbitrary` |

## Generators

Generators can be composed and combined independently of `Arbitrary`:

```swift
// Ranges
let smallInt = Gen.int(in: 1...100)
let probability = Gen.float(in: 0.0...1.0)

// Collections
let shortString = Gen.string(of: Gen.int(in: 1...10), from: Gen.alphanumericCharacter)
let nonEmptyArray = Gen.array(of: Gen.int(in: 0...99), count: Gen.int(in: 1...20))

// Weighted choice
let skewed = Gen.frequency([
    (9, Gen.int(in: 0...100)),
    (1, Gen.pure(Int.max))
])

// SIMD (arm64)
let point = Gen.simd2(in: -1.0...1.0)         // SIMD2<Float> in a square
let onCircle = Gen.unitCircle                   // unit circle rejection sampling
let inSphere = Gen.unitSphere                   // unit sphere rejection sampling
```

## Examples

The [`Examples/` directory](Examples/) contains complete runnable packages:

- **[BasicUsage](Examples/BasicUsage/)** — `forAll`, custom types, shrinking, seed reproduction
- **[StatefulExample](Examples/StatefulExample/)** — state machine modeling, command shrinking
- **[ParallelExample](Examples/ParallelExample/)** — concurrent testing, divergence detection

```bash
cd Examples/BasicUsage && swift test
```

## License

SwiftQC is released under the Apache License 2.0. See [LICENSE](LICENSE) for details.
