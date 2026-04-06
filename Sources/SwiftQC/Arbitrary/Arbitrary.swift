//
//  Arbitrary.swift
//  SwiftQC
//
//  Created by Sheldon Aristide on 5/12/25.
//  Copyright (c) 2025 Sheldon Aristide. All rights reserved.
//

/// A type that can be randomly generated and shrunk.
/// Conforming types must be `Sendable` for use in concurrent testing contexts.
public protocol Arbitrary: Sendable {
    associatedtype Value: Sendable

    /// A generator that produces random values of type `Value`.
    static var gen: Gen<Value> { get }

    /// A shrinker that produces simpler versions of a failing `Value`.
    static var shrinker: any Shrinker<Value> { get }
}

// MARK: - Tuple Arbitrary Conformances (2–9 elements)

public struct Tuple2<T1: Arbitrary, T2: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen) }
    public static var shrinker: any Shrinker<Value> { PairShrinker(T1.shrinker, T2.shrinker) }
}

public struct Tuple3<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen) }
    public static var shrinker: any Shrinker<Value> { TripleShrinker(T1.shrinker, T2.shrinker, T3.shrinker) }
}

public struct Tuple4<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen) }
    public static var shrinker: any Shrinker<Value> { QuadrupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker) }
}

public struct Tuple5<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary, T5: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value, T5.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen, T5.gen) }
    public static var shrinker: any Shrinker<Value> { QuintupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker, T5.shrinker) }
}

public struct Tuple6<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary, T5: Arbitrary, T6: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value, T5.Value, T6.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen, T5.gen, T6.gen) }
    public static var shrinker: any Shrinker<Value> { SextupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker, T5.shrinker, T6.shrinker) }
}

public struct Tuple7<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary, T5: Arbitrary, T6: Arbitrary, T7: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value, T5.Value, T6.Value, T7.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen, T5.gen, T6.gen, T7.gen) }
    public static var shrinker: any Shrinker<Value> { SeptupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker, T5.shrinker, T6.shrinker, T7.shrinker) }
}

public struct Tuple8<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary, T5: Arbitrary, T6: Arbitrary, T7: Arbitrary, T8: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value, T5.Value, T6.Value, T7.Value, T8.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen, T5.gen, T6.gen, T7.gen, T8.gen) }
    public static var shrinker: any Shrinker<Value> { OctupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker, T5.shrinker, T6.shrinker, T7.shrinker, T8.shrinker) }
}

public struct Tuple9<T1: Arbitrary, T2: Arbitrary, T3: Arbitrary, T4: Arbitrary, T5: Arbitrary, T6: Arbitrary, T7: Arbitrary, T8: Arbitrary, T9: Arbitrary>: Arbitrary, Sendable {
    public typealias Value = (T1.Value, T2.Value, T3.Value, T4.Value, T5.Value, T6.Value, T7.Value, T8.Value, T9.Value)
    public static var gen: Gen<Value> { zip(T1.gen, T2.gen, T3.gen, T4.gen, T5.gen, T6.gen, T7.gen, T8.gen, T9.gen) }
    public static var shrinker: any Shrinker<Value> { NonupleShrinker(T1.shrinker, T2.shrinker, T3.shrinker, T4.shrinker, T5.shrinker, T6.shrinker, T7.shrinker, T8.shrinker, T9.shrinker) }
}
