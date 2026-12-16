# Changelog

All notable changes to `radoxv/check` are documented in this file.

## [Unreleased]

## 0.3.0

- **Root `check` (`ddmin.v`):** added bounded, deterministic Zeller delta debugging (`ddmin_bytes`, `ddmin_indices`, `DdminConfig`, `DdminDedupPolicy`, `DdminStatus`, `DdminBytesReport`, `DdminIndicesReport`) with explicit `max_evals`/`max_steps` budgets, `ShrinkMatchPolicy` support, circular complement resume, subset-on-stall handling for non-monotonic predicates, optional exact content-verified open-addressing deduplication (`.exact_bounded` — zero hash-collision unsoundness), exact 1-minimality certification (`.minimized_one_minimal` vs `.budget_exhausted`), and idempotent `destroy()` under `-gc none` (verified by differential 1-minimality oracles on `N = 64, 256, 1024` scattered multi-token and non-monotonic inputs).
- **`check.fuzz` (`fuzz/fuzz.v`):** upgraded `Case.minimize` Phase 1/2 to check empty input upfront, use Zeller circular complement resume + subset-on-stall for non-monotonic crashes, and skip redundant single-byte re-scans once Phase 1 certifies 1-minimal deletion, preserving the existing `Case.minimize` API and contracts.
- **`check.concurrent` (`concurrent/dpor.v`):** added iterative Source-DPOR + Sleep Sets stateful interleaving exploration with a pre-allocated DFS workspace and sleep-snapshot race detection (`explore_dpor`, `replay_dpor_trace`, `DporConfig`, `DporReductionPolicy`, `DporStopPolicy`, `DporStatus`, `DporReport`, `DporTrace`, `DporReplayResult`, `ResourceAccess`, `AccessKind`, `StepEffect`, `DporProbeResult`, `DporStepResult`, plus ergonomic constructors) with explicit fail-closed resource/blocking dependency declarations, conservative conflict handling for `.opaque_global`, `AccessKind.opaque`, terminal failures, and `advance_ns > 0`, prefix replay divergence detection (`err_replay_divergence`), and idempotent `destroy()`. Matched both an independent recursive exhaustive enumerator and `.exhaustive_none` across 15 adversarial 2–4 actor models without budget truncation (reducing `3 × 3` grids from `1,680` to `1` / `6` schedules and `3 × 4` grids from analytic `34,650` to `1` / `6` schedules).
- **Contracts, Examples & Verification:** extended `check-core` (`14 -> 17` cases) and `check-concurrent` (`10 -> 13` cases) DRIFT contracts (`5 contracts / 60 cases` total), `examples/basic`, `make ext-probe`, and TSan multi-threaded tests for `ddmin` and `explore_dpor`.

## 0.2.0

- **Root `check` (`exhaustive.v`):** added deterministic zero-allocation-per-iteration exhaustive verification combinators over small generic POD alphabets and input buffers using plain function pointers plus borrowed `voidptr` (zero new runtime dependencies, `-gc none` leak-free and TSan race-free):
  - Single-sequence enumeration (`ExhaustiveSeqConfig`, `ExhaustiveSeqReport[T]`, `count_exhaustive_seqs`, `run_exhaustive_seq`, `decode_exhaustive_seq_into`) in shortlex order over `min_len..max_len`.
  - Pair-of-sequences enumeration (`ExhaustivePairConfig`, `PairOrder`, `PairLengths`, `ExhaustivePairReport[T]`, `count_exhaustive_pairs`, `run_exhaustive_pairs`, `decode_exhaustive_pair_into`) supporting `.by_total_len` (minimizing `len(a) + len(b)` first) and `.by_first_then_second` orders.
  - Streaming chunk-split enumeration (`ExhaustiveChunkSplitConfig`, `ChunkSplitPolicy`, `ExhaustiveChunkSplitReport`, `count_exhaustive_chunk_splits`, `run_exhaustive_chunk_splits`, `decode_exhaustive_chunk_split_into`) over `.non_empty_chunks` and `.allow_empty_chunks` cut boundaries.
  - Explicit fail-closed `.validate()`, `ExhaustiveBudgetPolicy` (`.require_complete` / `.stop_at_budget`), anti-vacuous `ExhaustiveStatus.all_discarded`, alphabet uniqueness and non-reflexive (`NaN`) rejection, checked `u64` power/binomial overflow guards, error-atomic `decode_*_into` replay, and idempotent `destroy()`.
- **CI, Release & Contracts:** updated `v_deps` in `.github/workflows/ci.yml` to `base@v0.2.4`, `memory@v0.2.0`, `kernels@v0.3.0`, `collections@v0.2.0`, and `tasks@v0.2.0`; enabled `attach_drift_evidence: true` in `.github/workflows/release.yml`; extended `check-core` DRIFT contract (`10 -> 14` cases, `54` total across 5 contracts), `examples/basic`, and `make ext-probe`.

## 0.1.0 — Initial Phase-02 Core/Infra release

- **Root `check`:** explicit-seed reproducible `Seed` (SplitMix64 `split`/`derive`,
  hex encode/parse), `Gen[T]` with explicit `EdgeBias` and unbiased Lemire
  samplers (`sample_i64`, `sample_u64`, `sample_f64`, `sample_bool`,
  `sample_bytes_into`, `sample_ascii_into`, `sample_weighted_index`), bounded
  deterministic `Shrinker[T]` (`shrink_i64_toward`, `shrink_u64_toward`,
  `shrink_f64_toward`, `shrink_bytes_into`), `run_property` / `property` with
  explicit `ValueLifetime` (`-gc none` leak-free dropping), and state-aware
  `run_model` with periodic restarts, vacuous-transition detection, and
  command-sequence minimization.
- **`check.fuzz`:** bounded deduplicated `Corpus`, deterministic zero-alloc
  `Mutator`, version-checked `Case` with CRC32C-framed binary encoding,
  `replay`, ddmin `minimize`, and feedback-guided `fuzz.run`.
- **`check.fault`:** reusable `FaultPlan`, heap-backed thread-safe named-point
  `FaultInjector` (`fail_next`, `fail_after`, `fail_every`, `fail_probabilistic`,
  `fail_always`, explicit `TriggerCap`, owner-bound `PointId`), virtual-clock
  `delay_ns`, `partial_io`, `corrupt_bytes`, `oom`, `timeout`, `error_code`
  failures with `Failure.raise()`, and deterministic `FaultReport` /
  `TraceEntry` replay.
- **`check.concurrent`:** thread-safe `History[I, O]` with generational
  `OpHandle` and explicit `TimestampMode`, iterative bounded Wing-Gong-Lowe
  `check_linearizability` supporting `BoundaryOrder`, `PendingPolicy`, and
  exact hash+eq memoization over pure value states `S`, self-contained
  cooperative `Schedule` runner (`round_robin`, `random_seeded`,
  `pct_bug_depth`) backed by read-only `base.clock.ManualClock`, and real
  OS-thread `run_stress` built on root `tasks.TaskGroup` with an abort-safe
  start gate.
- **`check.numerics`:** explicit `NumericMode` (`NaN`, `Inf`, `-0.0`,
  subnormals), overflow-safe `Tolerance` rules, exact IEEE 754 `f64`/`f32`
  `UlpDistance`, compensated `Oracle` comparisons (`kernels.numeric` +
  `kernels.stats`), ill-conditioned corpora, and `check_metamorphic_f64`.
- **Verification & Governance:** acyclic Phase-02 import audit (`base`,
  `memory`, `kernels`, root `tasks`), `vlint.toml` schema v2, Linux ASan/LSan/
  UBSan (`make lsan`), GCC ThreadSanitizer (`make tsan`), external consumer
  probe (`make ext-probe`), reproducible packaging (`make package`), and 5
  DRIFT schema 0.3 contracts (50 cases) with vendored bridge provenance.
