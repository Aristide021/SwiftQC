import Testing
import SwiftQC
import SwiftQCTesting

@Suite("Integration Tests")
struct IntegrationTests {
    @Test(.fixedSeed(12345))
    func testFixedSeedTraitPropagates() async {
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
        #expect(v1 == v2, "FixedSeedTrait(seed: 12345) and seed: 12345 should produce identical first values")
    }

    @Test
    func testExplicitSeedOverridesTraitSeed() async {
        // Use SeedOverrideHook directly (the hook FixedSeedTrait uses internally).
        nonisolated(unsafe) var traitRunFirstValue: Int? = nil
        await SeedOverrideHook.$current.withValue(99999) {
            _ = await forAll("Trait seed run") { (n: Int) in
                if traitRunFirstValue == nil { traitRunFirstValue = n }
            }
        }

        nonisolated(unsafe) var explicitRunFirstValue: Int? = nil
        await SeedOverrideHook.$current.withValue(99999) {
            _ = await forAll("Explicit seed run", seed: 11111) { (n: Int) in
                if explicitRunFirstValue == nil { explicitRunFirstValue = n }
            }
        }

        guard let v1 = traitRunFirstValue, let v2 = explicitRunFirstValue else {
            Issue.record("Both runs should have generated at least one value")
            return
        }
        #expect(v1 != v2, "Explicit seed should override trait seed and produce different values")
    }
}
