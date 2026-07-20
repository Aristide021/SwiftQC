//
//  SIMD+Arbitrary.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 4/6/26.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//
// Swift does not allow multiple conformances of the same generic type (e.g. SIMD2<Float>
// and SIMD2<Double> both conforming to Arbitrary directly), so we use per-width wrapper
// structs instead. These provide full Arbitrary support via SIMD2Arbitrary<Float>,
// SIMD3Arbitrary<Float>, etc., which work with all forAll overloads.

// MARK: - SIMD Lane Shrinker

/// Shrinker for SIMD vector types that independently shrinks each lane.
public struct SIMDShrinker<V: SIMD & Sendable>: Shrinker where V.Scalar: SIMDScalar {
    public typealias Value = V
    private let laneShrinker: any Shrinker<V.Scalar>

    public init(_ laneShrinker: any Shrinker<V.Scalar>) {
        self.laneShrinker = laneShrinker
    }

    public func shrink(_ value: V) -> [V] {
        var candidates: [V] = []
        for i in value.indices {
            for shrunkLane in laneShrinker.shrink(value[i]) {
                var candidate = value
                candidate[i] = shrunkLane
                candidates.append(candidate)
            }
        }
        return candidates
    }
}

// MARK: - Float16 (arm64 only)

#if arch(arm64)
/// Shrinker for `Float16` that moves values toward zero.
public struct Float16Shrinker: Shrinker {
    public typealias Value = Float16
    public func shrink(_ value: Float16) -> [Float16] {
        guard value.isFinite && value != 0.0 else { return [] }
        var shrunkValues: [Float16] = [0.0]
        let half = value / 2.0
        if half.isFinite && half != value && half != 0.0 { shrunkValues.append(half) }
        if abs(value) > 1.0 {
            let closer = value > 0 ? value - 1.0 : value + 1.0
            if closer.isFinite && closer != 0.0 && closer != half { shrunkValues.append(closer) }
        }
        let simple: [Float16] = [1.0, -1.0]
        for s in simple where abs(s) < abs(value) && value != s && !shrunkValues.contains(s) {
            shrunkValues.append(s)
        }
        return Array(Set(shrunkValues)).sorted { abs($0) < abs($1) }
    }
}

extension Float16: Arbitrary {
    public typealias Value = Float16
    public static var gen: Gen<Float16> { Gen.float(in: Float16(-100)...Float16(100)) }
    public static var shrinker: any Shrinker<Float16> { Float16Shrinker() }
}
#endif

// MARK: - SIMD2

/// `Arbitrary` conformance wrapper for `SIMD2<Scalar>`.
///
/// Use with `forAll` like:
/// ```swift
/// await forAll("test", SIMD2Arbitrary<Float>.self) { (v: SIMD2<Float>) in
///     // property over v
/// }
/// ```
public struct SIMD2Arbitrary<Scalar: Arbitrary & SIMDScalar>: Arbitrary
    where Scalar.Value == Scalar, SIMD2<Scalar>: Sendable
{
    public typealias Value = SIMD2<Scalar>
    public static var gen: Gen<SIMD2<Scalar>> {
        zip(Scalar.gen, Scalar.gen).map { SIMD2($0, $1) }
    }
    public static var shrinker: any Shrinker<SIMD2<Scalar>> {
        SIMDShrinker<SIMD2<Scalar>>(Scalar.shrinker)
    }
}

// MARK: - SIMD3

/// `Arbitrary` conformance wrapper for `SIMD3<Scalar>`.
public struct SIMD3Arbitrary<Scalar: Arbitrary & SIMDScalar>: Arbitrary
    where Scalar.Value == Scalar, SIMD3<Scalar>: Sendable
{
    public typealias Value = SIMD3<Scalar>
    public static var gen: Gen<SIMD3<Scalar>> {
        zip(Scalar.gen, Scalar.gen, Scalar.gen).map { SIMD3($0, $1, $2) }
    }
    public static var shrinker: any Shrinker<SIMD3<Scalar>> {
        SIMDShrinker<SIMD3<Scalar>>(Scalar.shrinker)
    }
}

// MARK: - SIMD4

/// `Arbitrary` conformance wrapper for `SIMD4<Scalar>`.
public struct SIMD4Arbitrary<Scalar: Arbitrary & SIMDScalar>: Arbitrary
    where Scalar.Value == Scalar, SIMD4<Scalar>: Sendable
{
    public typealias Value = SIMD4<Scalar>
    public static var gen: Gen<SIMD4<Scalar>> {
        zip(Scalar.gen, Scalar.gen, Scalar.gen, Scalar.gen).map { SIMD4($0, $1, $2, $3) }
    }
    public static var shrinker: any Shrinker<SIMD4<Scalar>> {
        SIMDShrinker<SIMD4<Scalar>>(Scalar.shrinker)
    }
}

// MARK: - SIMD8

/// `Arbitrary` conformance wrapper for `SIMD8<Scalar>`.
public struct SIMD8Arbitrary<Scalar: Arbitrary & SIMDScalar>: Arbitrary
    where Scalar.Value == Scalar, SIMD8<Scalar>: Sendable
{
    public typealias Value = SIMD8<Scalar>
    public static var gen: Gen<SIMD8<Scalar>> {
        Gen { data in
            var v = SIMD8<Scalar>()
            for i in v.indices { v[i] = try Scalar.gen._run(data) }
            return v
        }
    }
    public static var shrinker: any Shrinker<SIMD8<Scalar>> {
        SIMDShrinker<SIMD8<Scalar>>(Scalar.shrinker)
    }
}

// MARK: - SIMD16

/// `Arbitrary` conformance wrapper for `SIMD16<Scalar>`.
public struct SIMD16Arbitrary<Scalar: Arbitrary & SIMDScalar>: Arbitrary
    where Scalar.Value == Scalar, SIMD16<Scalar>: Sendable
{
    public typealias Value = SIMD16<Scalar>
    public static var gen: Gen<SIMD16<Scalar>> {
        Gen { data in
            var v = SIMD16<Scalar>()
            for i in v.indices { v[i] = try Scalar.gen._run(data) }
            return v
        }
    }
    public static var shrinker: any Shrinker<SIMD16<Scalar>> {
        SIMDShrinker<SIMD16<Scalar>>(Scalar.shrinker)
    }
}
