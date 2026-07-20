// CoverageCallbacks.c
// SwiftQC — SanCov (trace-pc-guard) callbacks and edge-count query API.
//
// These callbacks are called by the compiler-inserted instrumentation when the
// test binary is compiled with -sanitize-coverage=edge. When instrumentation is
// absent the callbacks are never called and swiftqc_sancov_is_instrumented()
// returns 0, making all coverage-guidance code a graceful no-op.
//
// Thread-safety: the counter is updated with an atomic fetch-add so concurrent
// test runs (ParallelRunner) don't lose counts. Guards are zeroed with a normal
// store; the worst that can happen under a race is a guard fires twice and the
// counter over-counts slightly — acceptable for heuristic coverage guidance.

#include "SwiftQCSanCov.h"
#include <stdint.h>
#include <stdatomic.h>

// __attribute__((no_sanitize("coverage"))) prevents the compiler from
// inserting guard calls inside these very functions, which would cause
// infinite recursion.
#define NO_SANCOV __attribute__((no_sanitize("coverage")))

static uint32_t        *g_guard_start  = 0;
static uint32_t        *g_guard_stop   = 0;
static _Atomic uint32_t g_unique_edges = 0;
static _Atomic int      g_instrumented = 0;

NO_SANCOV
void __sanitizer_cov_trace_pc_guard_init(uint32_t *start, uint32_t *stop) {
    if (start == stop || *start) return;   // empty range or already initialised
    g_guard_start = start;
    g_guard_stop  = stop;
    uint32_t n = (uint32_t)(stop - start);
    for (uint32_t i = 0; i < n; i++) start[i] = i + 1;
    atomic_store(&g_instrumented, 1);
}

NO_SANCOV
void __sanitizer_cov_trace_pc_guard(uint32_t *guard) {
    uint32_t val = *guard;
    if (val == 0) return;   // already seen
    *guard = 0;             // mark seen; future calls for this edge are free
    atomic_fetch_add(&g_unique_edges, 1);
}

// ── Query API ────────────────────────────────────────────────────────────────

int swiftqc_sancov_is_instrumented(void) {
    return atomic_load(&g_instrumented);
}

uint32_t swiftqc_sancov_total_edges(void) {
    return atomic_load(&g_unique_edges);
}

uint32_t swiftqc_sancov_guard_count(void) {
    if (!g_guard_start) return 0;
    return (uint32_t)(g_guard_stop - g_guard_start);
}
