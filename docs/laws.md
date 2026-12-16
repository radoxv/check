# Mathematical Laws & Independent Oracles — `radoxv/check`

Every module in `radoxv/check` ships both a focused unit/boundary/negative
suite (`<mod>_test.v`) and a deterministic mathematical-law and independent
oracle suite (`<mod>_laws_test.v`) using pinned seeds (reported on failure).
Oracles never share internal production predicates with the code under test.

---

## 1. `check` (`check_laws_test.v`)

- **Seed determinism & stream independence law:** `Seed.derive(i)` and
  `Seed.split()` are pure deterministic functions of `(lo, hi, algo, i)`
  verified against pinned hex golden vectors; derived sibling streams produce
  distinct non-colliding prefixes and `parse_seed(format_hex(s)) == s`
  round-trips bit-for-bit across both `pcg32_v1` and `xoshiro256ss_v1`.
- **Unbiased bounded sampling & full-span law:** Under `.uniform_only`,
  `sample_i64(low, high)` and `sample_u64(low, high)` stay strictly inside
  inclusive `[low, high]` including full `[min_i64, max_i64]`, `[0, max_u64]`,
  and extreme singletons (`[min_i64, min_i64]`, `[max_u64, max_u64]`) without
  overflow, verify rejection-sampling exact vectors near `2^63 + 1`, and pass
  uniformity sanity checks. Under `.edge_weighted`, the deduplicated edge
  branch never violates `[low, high]`; invalid bounds leave `rng` and `dst`
  untouched (verified against an untouched control stream and sentinel buffer).
- **Shrink termination & strict progress law:** For `shrink_i64_toward`,
  `shrink_u64_toward`, `shrink_f64_toward`, and `shrink_bytes_into`, every
  emitted candidate strictly lowers the well-founded rank (`u64` distance
  toward `target`; `(special_rank, ulp_dist)` for `f64`; shorter length or
  lexicographically smaller byte for bytes), guaranteeing finite termination
  with zero cycles or self-emissions even on `min_i64`, `max_u64`, subnormals,
  `NaN`, and `-0.0`.
- **Counterexample preservation & replay law:** Whenever `run_property` reports
  `.falsified`, re-evaluating `prop(report.counterexample)` MUST return `.fail`
  matching `ShrinkMatchPolicy` (preserving exact `failure_code` under
  `.same_failure_code`), and `gen.sample(report.failing_seed,
  report.failing_case_size)` MUST reproduce an original failing input.
- **Stateful model minimization & anti-vacuous law:** Against a deliberately
  buggy bounded counter (overflowing past threshold `K`), `run_model` falsifies
  reliably, shrinks the failing command sequence to minimal length `<= K`
  preserving `ShrinkMatchPolicy`, and replaying `report.failing_commands` from
  a fresh state reproduces the exact mismatch at `report.mismatch_step`. When
  `accepted_steps < cfg.min_accepted_steps`, `run_model` returns
  `.vacuous_transitions` instead of a false pass.
- **Exhaustive small-alphabet, pair, and chunk-split completeness & bijection law:**
  Against independent recursive sequence, Cartesian pair, and combination/
  composition generators plus closed-form `sum |A|^L` and binomial formulas,
  `run_exhaustive_seq`, `run_exhaustive_pairs` (`.by_total_len` and
  `.by_first_then_second`), and `run_exhaustive_chunk_splits` (`.non_empty_chunks`
  and `.allow_empty_chunks`) visit every element in exact deterministic order
  with zero duplicates, zero omissions, and exact `decode_exhaustive_*_into`
  bijection across all `0..total_cases-1`. Injected faults (including multiple
  simultaneous faults, an overlapping affix-trimming edit-distance defect, and
  a cross-chunk escape-carry streaming defect) are always caught at the
  shortest/fewest-cut lexicographically minimal counterexample. Targeted word-
  boundary suites (`63/64/65` and `127/128/129`) demonstrate that short
  exhaustive runs (`len <= 6`) must be paired with boundary probes to catch
  64-bit word defects.
- **Zeller `ddmin` exact 1-minimality & determinism law:** Across `N = 64, 256,
  1024` scattered multi-token inputs (bytes and ascending indices) and
  non-monotonic interference predicates (`[C, ..., A, ..., C] -> [A]`), both
  `DdminDedupPolicy.disabled` and `.exact_bounded` produce deterministic,
  failure-reproducing witnesses where independently removing every single
  element makes the predicate stop matching under `ShrinkMatchPolicy` whenever
  `status == .minimized_one_minimal`, and report honest `.budget_exhausted`
  when bounded by `max_evals` or `max_steps`.

## 2. `check.fuzz` (`fuzz/fuzz_laws_test.v`)

- **Case framing round-trip & integrity law:** For seeded random byte payloads
  of lengths `0..max_input_bytes`, `decode_case(encode_into(case))` preserves
  exact payload bytes, `target_id`, `target_version`, `seed`, and
  `coverage_hash`. Flipping any single bit anywhere in the encoded frame is
  deterministically rejected with `err_corrupt_case` (independent CRC32C check).
- **Mutator bound & determinism law:** Across seeded runs and all 7 mutation
  operators, `Mutator.next_into` always returns `0 <= out_len <= max_input_bytes`,
  produces identical byte output for identical seeds, and preserves error
  atomicity when `dst` is undersized.
- **Corpus deduplication & budget conservation law:** Adding a sequence of
  inputs with duplicates satisfies `corpus.len() <= max_entries`,
  `corpus.total_bytes() <= max_total_bytes`, exact byte conservation against an
  independent reference set of unique byte payloads, and zero mutation on
  rejection.
- **Crash minimization preservation law:** Given a target crashing whenever
  subsequence `"BUG!"` (or a predicate over byte sum) appears inside a padded
  buffer, `Case.minimize` strictly shrinks the input within budget and
  `minimized.replay(target)` MUST still return `.crash` matching
  `CrashMatchPolicy`.

## 3. `check.fault` (`fault/fault_laws_test.v`)

- **Exact seeded replay law:** Two `FaultInjector` instances built from the same
  `FaultPlan` (or one injector after `reset()`) driven by identical point
  sequences produce identical `(Failure, bool)` outcomes and identical
  `TraceEntry` logs (including `ManualClock` monotonic timestamps).
- **Trigger schedule oracle law:** Against independent arithmetic reference
  predicates (`hit == 0` for `once_next`, `skip <= hit < skip + count` for
  `after_n_hits`, `hit % period == offset` for `every_n_hits`, and empirical
  rate within binomial bounds for `probabilistic`), `FaultInjector.check`
  matches on every step over multi-rule configurations.
- **Trace & counter conservation law:** Across all committed (non-error)
  checks (known, pass-through unknown, injected, non-injected), `total_checks`
  equals committed invocations, `total_injected` equals observed `hit == true`
  count, and `trace_recorded + trace_dropped == total_checks` with
  `trace_recorded <= max_trace`. Rejected `.reject_unknown` errors mutate zero
  counters, RNG state, or traces.
- **Concurrent race-freedom & sequence monotonicity law (TSan):** Multi-threaded
  `FaultInjector.check` calls across shared points observe strictly increasing
  unique `TraceEntry.seq` values and exact sum conservation (`total_checks ==
  workers * checks_per_worker`) with 0 data races under `make tsan`.

## 4. `check.concurrent` (`concurrent/concurrent_laws_test.v`)

- **Linearizability soundness & completeness against brute-force oracle:** On
  small histories (`n <= 6`) of a register and fixed-array bounded FIFO queue,
  an independent brute-force oracle enumerates all subsets of pending
  (`completed == false`) operations and all permutations of `completed ∪
  chosen_pending`, verifying real-time precedence under `BoundaryOrder` and
  comparing `output_eq` strictly on completed operations. `check_linearizability`
  MUST agree with the brute-force oracle on 100% of generated histories (both
  `.linearizable` and `.non_linearizable`, with memoization disabled, enabled,
  constant-hash collision forced, and memo-table full).
- **Witness verification law:** Whenever `check_linearizability` returns
  `.linearizable`, replaying `report.linearization_order` directly on `Model`
  and verifying every real-time precedence edge independently MUST succeed.
- **Budget honesty law:** When `max_search_steps` is set smaller than required
  to explore a history, `check_linearizability` returns `.budget_exhausted`
  (never `.linearizable` and never `.non_linearizable`).
- **Controlled schedule replay & PCT bug-finding law:** Replaying a recorded
  `Schedule` via `replay_schedule` (carrying full clock/policy metadata)
  produces the exact same step trace, `final_mono_ns`, and outcome as
  `run_schedule` (and detects divergence on altered/truncated traces);
  `pct_bug_depth` deterministically discovers a planted depth-2 interleaving
  bug within bounded schedules; all-blocked actors deterministically report
  `.deadlocked`.
- **Source-DPOR + Sleep Sets completeness oracle law:** Against BOTH an
  independent recursive exhaustive enumerator (sharing no driver or replay code
  with `explore_dpor`) and `.exhaustive_none` without budget truncation across
  15 distinct 2–4 actor models (independent grids, partial-conflict grids,
  lost-update/ABA, AB-BA deadlock with explicit and opaque blocked probes,
  AB-BA + independent actor, Abdulla et al. 3-actor R/W chain, indirect enabling
  chain, dynamic disabling in both actor orders, data-dependent dynamic resource
  selection, bounded producer-consumer, 3 readers + 1 writer, conservative
  `.opaque_global` + `advance_ns > 0`, 3-actor dynamic conditional failure
  testing sleep-snapshot race detection, and early local failure + independent
  actor), `explore_dpor(.dpor_sleep_sets)` matches the **exact set of final
  states and deadlock/violation verdicts** while pruning redundant Mazurkiewicz-
  equivalent traces (including `3 × 4` grids: `1` and `6` schedules out of
  analytic `34,650`), and every captured `failing_trace` replays deterministically
  via `replay_dpor_trace` (0 data races under `make tsan`).
- **Real multi-threaded stress + abort-safe gate law (TSan):** Running
  `run_stress` with `tasks.TaskGroup` against a mutex-guarded linearizable
  register produces a history verified `.linearizable` (0 races under TSan);
  against a deliberately broken stale-read register it yields `.non_linearizable`;
  canceling `parent_ctx` or returning a worker error mid-barrier terminates
  promptly with zero deadlock and zero orphan threads.

## 5. `check.numerics` (`numerics/numerics_laws_test.v`)

- **IEEE 754 ULP lattice & `math.nextafter` oracle law:** For random finite
  `f64` values across positive, negative, subnormal, normal, and zero-crossing
  regimes, stepping `k` times via `math.nextafter(x, +Inf)` produces exact
  `ulp_distance_f64(x, stepped).distance == k`, symmetry `ulp(a, b) == ulp(b, a)`,
  `ulp(x, x) == 0`, and `ulp(-min_subnormal, +min_subnormal) == 2`.
- **Special-value matrix law (`NaN`, `+-Inf`, `-0.0`, subnormals):**
  Exhaustive Cartesian verification of `(NanMatchPolicy x InfMatchPolicy x
  SignedZeroPolicy x SubnormalPolicy)` against an independent truth table
  covering `+0.0`, `-0.0`, `qNaN`, `-qNaN`, `+Inf`, `-Inf`, and `min_subnormal`.
- **Overflow-safe difference & tolerance monotonicity law:** For extreme finite
  pairs (`+1.5e308` vs `-1.5e308`), `compare` and `compare_slices` never
  produce spurious `NaN` or false passes from `a - r` overflow; tightening
  `abs_tol` / `rel_tol` / `max_ulps` never turns a failing comparison into a
  passing one.
- **Compensated oracle & metamorphic invariance law:** `oracle_sum_f64` and
  `oracle_dot_f64` recover exact analytical sums on catastrophic-cancellation
  vectors (`[1e16, 1.0, -1e16] -> 1.0`), and `check_metamorphic_f64` verifies
  even/odd/monotone identities (`cos(-x) == cos(x)`, `sin(-x) == -sin(x)`) and
  catches deliberately injected violations at the exact worst index.
