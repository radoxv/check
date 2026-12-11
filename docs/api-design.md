# API Design Guidelines — `radoxv/check`

Design rules and review checklist for public APIs in `radoxv/check` following
**V Design Standard 0.2**. Approved behavioural guarantees live in
`.drift/contracts/check-*.toml`; this document records the conventions governing
every public symbol across the five modules.

## 1. Core Principles

1. **Native first.** Reuse V's native `[]T`, `string`, `?T`, `!T`, `IError`,
   `time.Duration`, and `assert` alongside `base.errors`, `base.clock`,
   `base.context`, `base.resources`, `memory`, `kernels.{random,bits,numeric,stats}`,
   and root `tasks`. Do not force a test runner DSL or assertion framework on
   consumers.
2. **Concrete types before interfaces.** Prefer concrete structs, value types,
   and function pointer + borrowed `voidptr` seams (`SampleFn[T]`,
   `ShrinkFn[T]`, `PropertyFn[T]`, `TargetFn`, `ActorStepFn`, `ScalarOracleFn`)
   so both GC default and `-gc none` achieve 0 interface-boxing leaks.
3. **Strict mechanism vs policy separation.** Never embed hidden defaults,
   implicit global RNGs, hidden wall-clock sleeps, or silent global epsilons.
   Seeds, PRNG algorithms, edge-case weights, shrink budgets, corpus caps,
   deduplication policies, unknown-point policies, linearizability boundary
   orders, pending-op policies, memoization policies, schedule policies, and
   `NaN`/`Inf`/`-0.0`/subnormal rules are explicit caller inputs.
4. **Fail-closed zero values and `.unset` enums.** Struct zero values
   (`Struct{}`) and `.unset` enum discriminants fail closed on every
   `!`-returning operation (`err_uninitialized` / `err_invalid_config` /
   `err_invalid_mode` / `err_invalid_tolerance`). Read-only queries (`is_valid`,
   `len`, `cap`) safely return zero/false; `destroy()` is a safe idempotent
   no-op on zero values.
5. **Explicit ownership and `*_into` slice discipline.** Formatting, sampling,
   mutation, binary encoding, trace retrieval, and ill-conditioned corpus
   generation provide `*_into(mut dst []T) !int` APIs that write into
   caller-supplied buffers without implicit heap growth, failing closed with
   `err_buffer_too_small` if undersized.
6. **Exact reproducibility and honest budgets.** Every failing property, model,
   fuzz case, fault run, or concurrency schedule preserves the exact seed,
   failing index/step, and explicit budget exhaustion status (`budget_exhausted`
   is never conflated with `passed` or `falsified`).
7. **Error atomicity.** Rejected mutations (`Corpus.add`, `FaultPlan.*`,
   `FaultInjector.at/check`, `History.record_invoke/record_return/add_operation`,
   `sample_*` on invalid bounds) validate upfront and leave live state and
   PRNG streams unchanged.
8. **Acyclic Phase-02 DAG.** Only `radoxv/base`, `radoxv/memory`,
   `radoxv/kernels`, root `radoxv/tasks`, and audited V 0.5.3 `vlib` may be
   imported in production (`make check-imports`).

## 2. Public Naming Conventions

English identifiers: `snake_case` for functions/fields and `PascalCase` for
types. No filler suffixes (`Manager`, `Helper`, `Service`, `Base`, `Impl`).

| Verb / Name | Meaning | Avoid using for |
| --- | --- | --- |
| `new_*` | Validate inputs and construct a local value/container | Hidden threads, global state, or I/O |
| `sample_*` / `sample` | Deterministic seeded draw from an explicit RNG or `Seed` | Reading OS entropy or global RNG |
| `shrink_*` / `minimize` | Deterministic budget-bounded reduction preserving failure | Exhaustive global optimality claim |
| `run_*` / `property` | Execute a bounded verification/falsification run returning a structured `*Report` | Formal proof or DRIFT gate replacement |
| `check` / `check_linearizability` | Evaluate a fault point or bounded linearizability oracle | Unbounded search or mutating external I/O |
| `compare` / `compare_slices` / `compare_with_oracle` | Compare numerical outputs under explicit `Tolerance` and `NumericMode` | Hidden global epsilon |
| `replay` / `replay_schedule` | Re-execute a recorded `Case` or `Schedule` deterministically | Mutating target version or skipping checks |
| `*_into` | Write output into caller-provided buffer without reallocation | Implicit allocation or silent truncation |
| `reset` | Restore counters/trace/RNG to initial configured state | Releasing backing storage |
| `destroy` | Release owned heap allocations idempotently (`-gc none`) | Partial cleanup leaving dangling pointers |

## 3. Absence, Errors, and Codes

- Use `?T` only for ordinary absence (`ShrinkFn[T]`, `Shrinker.candidate`,
  `shrink_*_toward`).
- Use `!(T, bool)` when normal absence and failure both exist (`FaultInjector.check`,
  `FaultInjector.check_id`, and `shrink_bytes_into` returning `(int, bool)` with
  `err_buffer_too_small` on undersized output). Never invent `!?T`.
- Use disjoint local integer error codes (`40000..40499`) paired with canonical
  `base.errors.Code` categories via `errors.new_literal(...)`. Control flow,
  tests, and DRIFT contracts inspect numeric codes and categories, never
  diagnostic prose.

## 4. API Review Checklist

- [ ] Native V/`vlib` + `base`/`memory`/`kernels`/root `tasks` reused first.
- [ ] Zero values, `.unset` policies, seeds, budgets, and ranges fail closed without partial mutation.
- [ ] Reproducibility token (`Seed`, `Case`, `Schedule`) allows exact replay of any reported failure.
- [ ] Budget exhaustion (`exhausted_discards`, `shrink_budget_exhausted`, `budget_exhausted`, `step_budget_exhausted`) is reported explicitly and never masked as a pass or falsification.
- [ ] Ownership and `-gc none` cleanup verified by `make lsan` (0 leaks), `make tsan` (0 races), and `make lint` (0 diagnostics).
- [ ] Import DAG stays acyclic (`make check-imports`) with zero forbidden or transitive `collections` dependencies.
- [ ] Module docs, mathematical law suites with independent oracles, and DRIFT contracts stay aligned.
