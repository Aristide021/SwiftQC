// GenCombinators.swift
// SwiftQC ergonomic generator extensions

// MARK: - Collection conveniences

extension Gen {
    /// Produces arrays with count drawn uniformly from the given range.
    ///
    /// Shorthand for `array(of: .int(in: range))`.
    ///
    /// ```swift
    /// // Generate arrays of 3–10 random integers
    /// let gen = Gen<Int>.int(in: 0...100).array(in: 3...10)
    /// ```
    @inlinable
    public func array(in range: ClosedRange<Int>) -> Gen<[Value]> {
        array(of: Gen<Int>.int(in: range))
    }

    /// Produces arrays with a fixed count.
    @inlinable
    public func array(ofCount count: Int) -> Gen<[Value]> {
        array(of: .always(count))
    }
}

// MARK: - Selection

extension Gen {
    /// Picks one generator from the array, each with equal probability.
    ///
    /// ```swift
    /// let gen = Gen<Int>.oneOf([.always(0), .int(in: 1...10), .always(100)])
    /// ```
    @inlinable
    public static func oneOf(_ gens: [Gen]) -> Gen {
        precondition(!gens.isEmpty, "Gen.oneOf requires at least one generator")
        let uMax = UInt64(gens.count - 1)
        return Gen { data in
            let idx = Int(try data.drawUInt64(max: uMax))
            return try gens[idx]._run(data)
        }
    }

    /// Picks one generator from the variadic list, each with equal probability.
    @inlinable
    public static func oneOf(_ gens: Gen...) -> Gen {
        oneOf(gens)
    }

    /// Alias for `frequency` with a cleaner label for weighted selection.
    ///
    /// ```swift
    /// let gen = Gen<Int>.weighted(
    ///     (5, .int(in: 1...10)),
    ///     (1, .always(0)),
    ///     (1, .always(100))
    /// )
    /// ```
    @inlinable
    public static func weighted(_ pairs: (Int, Gen)...) -> Gen {
        frequency(pairs)
    }
}

// MARK: - Optional / Result helpers

extension Gen {
    /// Produces an optional value with a configurable nil probability.
    ///
    /// - Parameter nilProbability: A value in `0...1`. Default 0.25 (nil ~25% of the time).
    public func optional(nilProbability: Double = 0.25) -> Gen<Value?> {
        precondition((0.0...1.0).contains(nilProbability), "nilProbability must be between 0 and 1")
        let nilWeight = Int(nilProbability * 100)
        let someWeight = 100 - nilWeight
        guard someWeight > 0 else { return .always(nil) }
        guard nilWeight > 0 else { return map(Optional.some) }
        return Gen<Value?>.frequency(
            (nilWeight, .always(nil)),
            (someWeight, map(Optional.some))
        )
    }
}

// MARK: - Numeric shorthands

extension Gen where Value == Int {
    /// Generates a positive integer in `1...max`.
    @inlinable
    public static func positive(max: Int = 1000) -> Gen {
        .int(in: 1...max)
    }

    /// Generates a non-negative integer in `0...max`.
    @inlinable
    public static func nonNegative(max: Int = 1000) -> Gen {
        .int(in: 0...max)
    }
}

// MARK: - String convenience

extension Gen where Value == String {
    /// Generates strings of alphanumeric characters with length in the given range.
    public static func alphanumeric(length: ClosedRange<Int> = 1...20) -> Gen<String> {
        Gen<Character>.letterOrNumber.string(of: .int(in: length))
    }

    /// Generates strings of alphabetic characters with length in the given range.
    public static func alphabetic(length: ClosedRange<Int> = 1...20) -> Gen<String> {
        Gen<Character>.letter.string(of: .int(in: length))
    }
}
