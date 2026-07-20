#pragma once
#include <stdint.h>

/// Returns 1 if SanCov instrumentation is active (callbacks fired), 0 otherwise.
int swiftqc_sancov_is_instrumented(void);

/// Total number of unique edges seen since program start.
/// Increments monotonically as new edges are discovered.
uint32_t swiftqc_sancov_total_edges(void);

/// Total number of PC guards registered (== number of instrumented edges in the binary).
uint32_t swiftqc_sancov_guard_count(void);
