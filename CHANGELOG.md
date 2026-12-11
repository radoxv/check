# Changelog

All notable changes to `radoxv/check` are documented in this file.

## [Unreleased]

- Align CI dependency pins to `radoxv/base` v0.2.2 and root `radoxv/tasks` v0.1.1.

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
