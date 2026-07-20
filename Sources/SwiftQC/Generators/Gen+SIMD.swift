//
//  Gen+SIMD.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 4/6/26.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

// MARK: - SIMD2<Float> generators

extension Gen where Value == SIMD2<Float> {
    /// Generates a `SIMD2<Float>` with each lane drawn uniformly from `range`.
    public static func simd2(in range: ClosedRange<Float> = -1...1) -> Gen {
        zip(.float(in: range), .float(in: range)).map { SIMD2($0, $1) }
    }

    /// Generates a uniformly distributed unit vector on the 2D unit circle.
    ///
    /// Uses rejection sampling: generates random points in `[-1, 1]²` and
    /// normalizes those that fall inside the unit disk. Acceptance rate ≈ 78%.
    public static var unitCircle: Gen<SIMD2<Float>> {
        Gen { data in
            try data.withLegacyRNG { rng in
                while true {
                    let x = Float.random(in: -1...1, using: &rng)
                    let y = Float.random(in: -1...1, using: &rng)
                    let lenSq = x * x + y * y
                    if lenSq > 0 && lenSq <= 1 {
                        let len = lenSq.squareRoot()
                        return SIMD2(x / len, y / len)
                    }
                }
            }
        }
    }
}

// MARK: - SIMD3<Float> generators

extension Gen where Value == SIMD3<Float> {
    /// Generates a `SIMD3<Float>` with each lane drawn uniformly from `range`.
    public static func simd3(in range: ClosedRange<Float> = -1...1) -> Gen {
        zip(.float(in: range), .float(in: range), .float(in: range)).map { SIMD3($0, $1, $2) }
    }

    /// Generates a uniformly distributed unit vector on the 3D unit sphere.
    ///
    /// Uses rejection sampling inside the unit ball. Acceptance rate ≈ 52%.
    public static var unitSphere: Gen<SIMD3<Float>> {
        Gen { data in
            try data.withLegacyRNG { rng in
                while true {
                    let x = Float.random(in: -1...1, using: &rng)
                    let y = Float.random(in: -1...1, using: &rng)
                    let z = Float.random(in: -1...1, using: &rng)
                    let lenSq = x * x + y * y + z * z
                    if lenSq > 0 && lenSq <= 1 {
                        let len = lenSq.squareRoot()
                        return SIMD3(x / len, y / len, z / len)
                    }
                }
            }
        }
    }
}

// MARK: - SIMD4<Float> generators

extension Gen where Value == SIMD4<Float> {
    /// Generates a `SIMD4<Float>` with each lane drawn uniformly from `range`.
    public static func simd4(in range: ClosedRange<Float> = -1...1) -> Gen {
        zip(.float(in: range), .float(in: range), .float(in: range), .float(in: range))
            .map { SIMD4($0, $1, $2, $3) }
    }
}

// MARK: - SIMD2<Double> generators

extension Gen where Value == SIMD2<Double> {
    /// Generates a `SIMD2<Double>` with each lane drawn uniformly from `range`.
    public static func simd2(in range: ClosedRange<Double> = -1...1) -> Gen {
        zip(.double(in: range), .double(in: range)).map { SIMD2($0, $1) }
    }

    /// Generates a uniformly distributed unit vector on the 2D unit circle (Double precision).
    public static var unitCircle: Gen<SIMD2<Double>> {
        Gen { data in
            try data.withLegacyRNG { rng in
                while true {
                    let x = Double.random(in: -1...1, using: &rng)
                    let y = Double.random(in: -1...1, using: &rng)
                    let lenSq = x * x + y * y
                    if lenSq > 0 && lenSq <= 1 {
                        let len = lenSq.squareRoot()
                        return SIMD2(x / len, y / len)
                    }
                }
            }
        }
    }
}

// MARK: - SIMD3<Double> generators

extension Gen where Value == SIMD3<Double> {
    /// Generates a `SIMD3<Double>` with each lane drawn uniformly from `range`.
    public static func simd3(in range: ClosedRange<Double> = -1...1) -> Gen {
        zip(.double(in: range), .double(in: range), .double(in: range)).map { SIMD3($0, $1, $2) }
    }

    /// Generates a uniformly distributed unit vector on the 3D unit sphere (Double precision).
    public static var unitSphere: Gen<SIMD3<Double>> {
        Gen { data in
            try data.withLegacyRNG { rng in
                while true {
                    let x = Double.random(in: -1...1, using: &rng)
                    let y = Double.random(in: -1...1, using: &rng)
                    let z = Double.random(in: -1...1, using: &rng)
                    let lenSq = x * x + y * y + z * z
                    if lenSq > 0 && lenSq <= 1 {
                        let len = lenSq.squareRoot()
                        return SIMD3(x / len, y / len, z / len)
                    }
                }
            }
        }
    }
}

// MARK: - SIMD4<Double> generators

extension Gen where Value == SIMD4<Double> {
    /// Generates a `SIMD4<Double>` with each lane drawn uniformly from `range`.
    public static func simd4(in range: ClosedRange<Double> = -1...1) -> Gen {
        zip(.double(in: range), .double(in: range), .double(in: range), .double(in: range))
            .map { SIMD4($0, $1, $2, $3) }
    }
}
