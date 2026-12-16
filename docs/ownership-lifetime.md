# Ownership, Lifetime (`-gc none`), Concurrency, and Error Atomicity

This document specifies the memory ownership, lifecycle, thread-safety, and
error-atomicity invariants of `radoxv/check` under both **V default GC** and
**`-gc none`** (targeted for **0 leaks** under Linux GCC ASan/LSan/UBSan via
`make lsan` and **0 data races** under GCC ThreadSanitizer via `make tsan`).

Because V does not provide static borrow checking or automatic RAII
destructors, `radoxv/check` enforces deterministic lifetimes via single-owner
handles with idempotent `destroy()`, pre-allocated flat backing buffers (zero
unbounded growth reallocations), explicit `ValueLifetime` dropping for generic
property values, inline fixed-width ASCII identifiers (`PointName`,
`BackendLabel`) to eliminate heap string churn, and static-literal
`StructuredError` messages (note: `base.errors.new_literal` still allocates an
owned boxed `IError` that callers must release via `errors.destroy_error(err)`
under `-gc none`).

---

## 1. Ownership & Concurrency Matrix

| Category | Public types | Thread-safety | Cleanup under `-gc none` | Copy / sharing rule |
| --- | --- | --- | --- | --- |
| **Pure value (0 heap)** | `Seed`, `EdgeBias`, `Gen[T]`, `Shrinker[T]`, `Verdict`, `PropertyConfig`, `ModelConfig`, `StepResult`, `PairLengths`, `ExhaustiveSeqConfig`, `ExhaustivePairConfig`, `ExhaustiveChunkSplitConfig`, `DdminConfig`, `fuzz.TargetConfig`, `fuzz.Target`, `fuzz.TargetOutcome`, `fuzz.MinimizeConfig`, `fuzz.MinimizeStats`, `fuzz.MutatorConfig`, `fuzz.Mutator`, `fuzz.MutationResult`, `fuzz.RunConfig`, `fault.PointName`, `fault.PointId`, `fault.TriggerCap`, `fault.Failure`, `fault.PlanConfig`, `fault.TraceEntry`, `fault.FaultReport`, `concurrent.HistoryConfig`, `concurrent.OpHandle`, `concurrent.Operation[I, O]`, `concurrent.Model[S, I, O]`, `concurrent.CheckConfig`, `concurrent.ActorStepResult`, `concurrent.ScheduleConfig`, `concurrent.ScheduleChoice`, `concurrent.StressConfig`, `concurrent.ResourceAccess`, `concurrent.DporProbeResult`, `concurrent.DporStepResult`, `concurrent.DporConfig`, `concurrent.DporReplayResult`, `numerics.NumericMode`, `numerics.Tolerance`, `numerics.UlpDistance`, `numerics.CompareReport`, `numerics.BackendLabel`, `numerics.ErrorReport`, `numerics.Oracle`, `numerics.MetamorphicReport` | Value (no shared mutable state; `Mutator` externally synchronized) | None | Freely copyable (`Mutator` copies fork RNG state; `PointId` and `OpHandle` are owner/generation checked) |
| **Borrowed non-owning view** | Slices returned by `fuzz.Case.bytes()` and `fuzz.Corpus.at()`; slices passed into `ExhaustiveSeqFn`, `ExhaustivePairFn`, `ExhaustiveChunkSplitFn`, `DdminBytesFn`, and `DdminIndicesFn` callbacks | Valid only while owning container/runner call is live and unmutated | Never free borrowed views | Do not outlive owner or callback invocation |
| **Single-owner heap container** | `PropertyReport[T]` (when `ValueLifetime == .owned_drop`), `ModelReport[C]`, `ExhaustiveSeqReport[T]`, `ExhaustivePairReport[T]`, `ExhaustiveChunkSplitReport`, `DdminBytesReport`, `DdminIndicesReport`, `fuzz.Case`, `fuzz.Corpus`, `fuzz.FuzzReport`, `fault.FaultPlan`, `concurrent.Counterexample`, `concurrent.LinearizabilityReport`, `concurrent.Schedule`, `concurrent.ScheduleReport`, `concurrent.ExplorationReport`, `concurrent.DporTrace`, `concurrent.DporReport` | Single owner (externally synchronized) | Call `destroy()` idempotently (including `Counterexample.destroy()`, `PropertyReport.destroy()`, `Exhaustive*Report.destroy()`, `Ddmin*Report.destroy()`, `ScheduleReport.destroy()`, `DporTrace.destroy()`, `DporReport.destroy()`) | Single owner only; never destroy shallow copies |
| **Thread-safe heap-backed handle** | `fault.FaultInjector`, `concurrent.History[I, O]` (all mutable state behind a single heap pointer guarded by `&sync.Mutex`) | Safe for concurrent calls via pointer (`&T` / `mut T`) while live | Single controller destroys via `destroy()` strictly **after** all worker threads have joined | Pass by pointer/reference to workers; never shallow-copy or double-destroy |

---

## 2. Generic Value Lifetime Protocol (`check.run_property[T]`)

When testing heap-owning types `T` (for example, `[]u8` or structs owning heap
buffers) under `-gc none`, dropping discarded samples and rejected shrink
candidates is mandatory to prevent leaks, while double-dropping or aliasing
values causes use-after-free.

`check.run_property[T]` enforces an explicit single-owner, non-aliasing
protocol:

1. `PropertyConfig.value_lifetime` is mandatory (`.unset` fails closed with
   `err_invalid_config`):
   - **`.value_pod`:** `T` owns no heap resources; `drop_fn` MUST be `nil`.
   - **`.owned_drop`:** `T` owns heap resources; `drop_fn` MUST be non-nil.
2. **Mandatory callback ownership contract (`.owned_drop`):**
   - `Gen[T]` returns a freshly owned value `T`.
   - `PropertyFn[T]` receives `value T` as a **read-only borrow** (must never
     free or retain ownership of it).
   - `ShrinkFn[T]` receives `current T` as a **read-only borrow** and MUST
     return a **freshly owned, non-aliasing** candidate `T` (never a borrowed
     subslice or shared pointer view into `current`!).
3. **Single-owner transitions:**
   - Passing or discarded samples are immediately passed to `drop_fn(mut val)`.
   - On the first failing sample, `best` becomes the single live owner.
   - Each shrink candidate `cand` that does not reproduce the failure (per
     `ShrinkMatchPolicy`) is immediately dropped via `drop_fn(mut cand)`.
   - When `cand` reproduces the failure, `drop_fn(mut best)` frees the
     superseded value and `best = cand` takes sole ownership.
4. `PropertyReport[T]` stores `value_lifetime`, `drop_fn`, and **only** the
   final minimized `counterexample`. Calling `report.destroy()` takes zero
   arguments and frees `counterexample` idempotently using the stored `drop_fn`.
   The original unshrunk counterexample is reproduced deterministically via
   `gen.sample(report.failing_seed, report.failing_case_size)`.
5. `check.property[T]` destroys any owned `counterexample` before returning
   `err_property_failed` or `err_discards_exhausted` so error paths leak 0
   bytes.
6. **POD constraint for model & linearizability generic types:** `ModelReport[C]`
   commands `C`, `History[I, O]` operation payloads `I`/`O`, and `Model[S, I, O]`
   states `S` MUST be pure value/POD types (zero heap pointers or aliased
   backing slices). That guarantees zero cross-branch state aliasing in WGL DFS
   and zero payload leaks when `History.destroy()`, `ModelReport.destroy()`, or
   memo-table eviction runs under `-gc none`.

---

## 3. Pre-Allocated Flat Storage & Nested Owner Transfers

Under `-gc none`, growing a plain V slice via `<<` past `cap` leaks the
superseded backing array, and `map[string]T` rehashing/key extraction introduces
leak and nondeterministic iteration hazards. Therefore:

- `fuzz.Corpus` pre-allocates `[]CorpusEntry{cap: cfg.max_entries}` after
  validating `memory.check_array_metadata_cap`, rejects entries past
  `max_entries` or `max_total_bytes` upfront, and frees every entry's `[]u8`
  individually before freeing the outer array in `destroy()`.
- `fuzz.run` allocates its two working mutation scratch buffers
  (`len == target.max_input_bytes`) **once** before the iteration loop and frees
  them in `defer` (0 scratch allocations per iteration; retaining a newly
  discovered corpus entry or crash `Case` explicitly allocates its own owned
  byte buffer).
- `Case.minimize` ALWAYS returns a freshly owned, independently destroyable
  `Case` (deep-copying `c.data` even when 0 shrink steps occur, so destroying
  either the original or minimized `Case` never aliases or double-frees).
- `fault.FaultPlan` and `fault.FaultInjector` store points as inline `PointName`
  (`[64]u8` + `u8` len) in pre-allocated flat slices (`cap: max_points`,
  `cap: max_rules`, bounded `cap: max_trace`), eliminating all heap string
  allocations during `check(point)`. `new_injector(&plan)` deep-copies the plan
  into an independent heap `InjectorState` with a fresh `owner_id`.
- `concurrent.History[I, O]` holds a single heap `HistoryState[I, O]` with
  pre-allocated `[]Operation[I, O]{cap: cfg.max_ops}` and generation counter.
- `concurrent.check_linearizability` snapshots the history under lock into a
  stack/pre-allocated local buffer, releases the lock before invoking any user
  `Model` callbacks, pre-allocates its explicit iterative DFS frame stack and
  optional memo table once, and transfers freshly allocated witness /
  counterexample slices into `LinearizabilityReport` while freeing all DFS
  scratch in `defer`.
- `concurrent.explore_schedules` destroys every passing `ScheduleReport`
  immediately and moves (without copying) the failing `ScheduleReport` into
  `ExplorationReport.failing_report` (clearing the local handle so only
  `ExplorationReport.destroy()` frees it).
- `numerics` (`compare`, `compare_slices`, `compare_with_oracle`,
  `check_metamorphic_f64`) uses inline `BackendLabel` (`[48]u8` + `u8` len) and
  pure value reports — **0 heap allocations** on every path.

---

## 4. Thread Safety, Quiescence, and `tasks.TaskGroup` Integration

- **`fault.FaultInjector`:** All state lives behind a single heap pointer
  guarded by `&sync.Mutex`. Rule registration, `check`, `check_id`, `reset`,
  `report`, and `copy_trace_into` linearize under the same mutex (0 data races
  under `make tsan`). Callers must join all threads referencing `&FaultInjector`
  before calling `destroy()`.
- **`concurrent.History[I, O]`:** All state lives behind a single heap pointer
  guarded by `&sync.Mutex`. `record_invoke`, `record_return`, `add_operation`,
  `at`, `reset`, and `check_linearizability` snapshot under the same lock.
- **`concurrent.run_stress`:** Uses a controller-owned **open/abort start gate**
  (never an uninterruptible N-party barrier!) together with root
  `tasks.new_group` (`max_concurrency: cfg.worker_count`, `error_policy:
  .fail_fast`). Any setup failure, partial `spawn` failure, parent context
  cancellation, or worker error aborts the gate and wakes all parked workers
  **before** `TaskGroup.wait` / `TaskGroup.destroy` unconditionally joins every
  spawned thread. Gate and per-worker state are freed only after full join; on
  any error, `History[I, O]` is destroyed before returning the error (zero
  orphan threads, zero leaks).
- **Clock borrowing contract (`base.clock.ManualClock`):** `FaultPlan`,
  `FaultInjector`, and `History` store a borrowed `base.context.MonotonicClockRef`.
  When backed by a `ManualClock`, the `ManualClock` MUST outlive every plan,
  injector, or history referencing its `monotonic_source()`.
- **Concurrent exhaustive verification (`check.run_exhaustive_*`):** All three
  exhaustive runners and `decode_exhaustive_*_into` decoders hold zero shared
  mutable state and are safe to invoke concurrently across threads on read-only
  inputs. Note a V 0.5.3 `vlib` runtime detail: slicing a shared `[]T` via
  `input[a..b]` sets `array.flags |= has_slices` non-atomically on first slice,
  so concurrent `run_exhaustive_chunk_splits` callbacks sharing one `input []T`
  should read by index (`input[i]`) or operate on per-thread `input` copies.

---

## 5. Error Handling & Error Atomicity

- Every returned `IError` is created with `base.errors.new_literal(...)`
  (static ASCII literal message; boxed `StructuredError` owned by the caller
  and released via `errors.destroy_error(err)` under `-gc none`).
- Validation happens before any state or PRNG mutation:
  - Invalid ranges/policies in `sample_i64`, `sample_u64`, `sample_f64`,
    `sample_bytes_into`, `sample_weighted_index` leave `rng` and `dst` untouched.
  - Rejected `Corpus.add` (oversized, full, or byte-budget exceeded) leaves
    `Corpus` entries, counts, and byte totals unchanged.
  - Rejected `FaultPlan` / `FaultInjector` rule registration, foreign `PointId`,
    or unknown-point error under `.reject_unknown` leaves existing points,
    rules, hit counters, `total_checks`, RNG, and trace unchanged.
  - Rejected `History.record_invoke` (full), `record_return` (invalid/stale/
    already completed `OpHandle`), or `add_operation` (invalid interval) leaves
    recorded operations unchanged.
