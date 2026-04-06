import Testing
import SwiftQC

@Suite("Integration Tests")
struct IntegrationTests {
    @Test(.fixedSeed(12345))
    func testFixedSeedTraitPropagates() async {
        // Capture the first value produced by the trait-injected seed.
        // nonisolated(unsafe) is safe here because forAll is sequential —
        // the closure is never called concurrently within a single forAll run.
        nonisolated(unsafe) var traitRunFirstValue: Int? = nil
        _ = await forAll("Capture trait seed value") { (n: Int) in
            if traitRunFirstValue == nil { traitRunFirstValue = n }
        }

        nonisolated(unsafe) var explicitRunFirstValue: Int? = nil
        _ = await forAll("Capture explicit seed value", seed: 12345) { (n: Int) in
            if explicitRunFirstValue == nil { explicitRunFirstValue = n }
        }

        guard let v1 = traitRunFirstValue, let v2 = explicitRunFirstValue else {
            Issue.record("Both runs should have generated at least one value")
            return
        }

        // The same seed must produce the same first generated value.
        #expect(v1 == v2, "FixedSeedTrait(seed: 12345) and seed: 12345 should produce identical first values")
    }

    @Test
    func testExplicitSeedOverridesTraitSeed() async {
        // An explicit seed passed to forAll must take precedence over the trait seed.
        nonisolated(unsafe) var traitRunFirstValue: Int? = nil
        await FixedSeedTrait.$currentSeed.withValue(99999) {
            _ = await forAll("Trait seed run") { (n: Int) in
                if traitRunFirstValue == nil { traitRunFirstValue = n }
            }
        }

        nonisolated(unsafe) var explicitRunFirstValue: Int? = nil
        await FixedSeedTrait.$currentSeed.withValue(99999) {
            _ = await forAll("Explicit seed run", seed: 11111) { (n: Int) in
                if explicitRunFirstValue == nil { explicitRunFirstValue = n }
            }
        }

        guard let v1 = traitRunFirstValue, let v2 = explicitRunFirstValue else {
            Issue.record("Both runs should have generated at least one value")
            return
        }

        // Seeds 99999 and 11111 are different, so the first generated values should differ.
        #expect(v1 != v2, "Explicit seed should override trait seed and produce different values")
    }
}
