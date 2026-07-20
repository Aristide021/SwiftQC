// Zip.swift
// Originally from pointfreeco/swift-gen (MIT License)
// Vendored and extended by SwiftQC

// MARK: - Binary zip (2-arity)

/// Combines two generators into a single generator of pairs.
@inlinable
public func zip<A: Sendable, B: Sendable>(_ a: Gen<A>, _ b: Gen<B>) -> Gen<(A, B)> {
    Gen<(A, B)> { data in (try a._run(data), try b._run(data)) }
}

// MARK: - Higher-arity zip (3–10)

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>
) -> Gen<(A, B, C)> {
    zip(zip(a, b), c).map { ($0.0, $0.1, $1) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>
) -> Gen<(A, B, C, D)> {
    zip(zip(a, b), c, d).map { ($0.0, $0.1, $1, $2) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>
) -> Gen<(A, B, C, D, E)> {
    zip(zip(a, b), c, d, e).map { ($0.0, $0.1, $1, $2, $3) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable, F: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>, _ f: Gen<F>
) -> Gen<(A, B, C, D, E, F)> {
    zip(zip(a, b), c, d, e, f).map { ($0.0, $0.1, $1, $2, $3, $4) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable, F: Sendable, G: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>, _ f: Gen<F>, _ g: Gen<G>
) -> Gen<(A, B, C, D, E, F, G)> {
    zip(zip(a, b), c, d, e, f, g).map { ($0.0, $0.1, $1, $2, $3, $4, $5) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable, F: Sendable, G: Sendable, H: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>, _ f: Gen<F>, _ g: Gen<G>, _ h: Gen<H>
) -> Gen<(A, B, C, D, E, F, G, H)> {
    zip(zip(a, b), c, d, e, f, g, h).map { ($0.0, $0.1, $1, $2, $3, $4, $5, $6) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable, F: Sendable, G: Sendable, H: Sendable, I: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>, _ f: Gen<F>, _ g: Gen<G>, _ h: Gen<H>, _ i: Gen<I>
) -> Gen<(A, B, C, D, E, F, G, H, I)> {
    zip(zip(a, b), c, d, e, f, g, h, i).map { ($0.0, $0.1, $1, $2, $3, $4, $5, $6, $7) }
}

@inlinable
public func zip<A: Sendable, B: Sendable, C: Sendable, D: Sendable, E: Sendable, F: Sendable, G: Sendable, H: Sendable, I: Sendable, J: Sendable>(
    _ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>, _ d: Gen<D>, _ e: Gen<E>, _ f: Gen<F>, _ g: Gen<G>, _ h: Gen<H>, _ i: Gen<I>, _ j: Gen<J>
) -> Gen<(A, B, C, D, E, F, G, H, I, J)> {
    zip(zip(a, b), c, d, e, f, g, h, i, j).map { ($0.0, $0.1, $1, $2, $3, $4, $5, $6, $7, $8) }
}
