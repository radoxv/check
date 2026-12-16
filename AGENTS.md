# AGENTS.md — radoxv/check

Explicit-policy V verification and falsification library (pinned compiler in
`.v-version` and `tools/v-commit`). `check.v` (+ `gen.v`, `shrink.v`,
`property.v`, `model.v`, `exhaustive.v`) forms the root module `check`; `fuzz`,
`fault`, `concurrent`, and `numerics` are submodules. Support default GC and
`-gc none`.

## Read only what the change needs

1. Start with `README.md`, the target module, and its nearby tests. When DRIFT
   is active, query `drift recall query` to locate the relevant seam.
2. Public API -> `docs/api-design.md` and `docs/modules/<module>.md`.
3. Manual memory (`-gc none`), thread safety, or error atomicity ->
   `docs/ownership-lifetime.md` and `docs/laws.md`.
4. Covered behaviour -> only the affected `.drift/contracts/check-<module>.toml`
   (`check-core.toml` for root) and `docs/contract.md`.
5. V compiler or `vlib` bugs -> follow the
   [upstream V guide](https://github.com/radoxv/.github/blob/main/docs/upstream-v.md).

## Hard invariants

- **Acyclic Phase-02 DAG:** `radoxv/base`, `radoxv/memory`, `radoxv/kernels`,
  and root `radoxv/tasks` are the only external runtime dependencies. Never
  import `tasks.*` submodules (which pull `collections`), nor `collections`,
  `codec`, `storage`, `flow`, `query`, `bench`, `inspect`, `simulation`, `ai`,
  or `drift_v`. Run `make check-imports`.
- **Fail closed, zero hidden globals:** reject `.unset` policies, invalid zero
  values, invalid seeds, negative/zero budgets, out-of-bounds indices, and
  non-finite inputs where disallowed. Never use implicit global RNGs or hidden
  wall-clock sleeps (`time.sleep`). Failed operations must leave live state
  unchanged.
- **Explicit epistemic limits:** never claim formal proof, exhaustive coverage,
  certification, or compiler-instrumented SanitizerCoverage when running
  in-process feedback fuzzing or bounded model/linearizability checks.
- **Manual-memory & concurrency safety (`-gc none`):** use plain function
  pointers + borrowed `voidptr` (no capturing closures or interface boxing).
  Make every owning type's `destroy()` idempotent (`PropertyReport.destroy`,
  `ModelReport.destroy`, `ExhaustiveSeqReport.destroy`,
  `ExhaustivePairReport.destroy`, `ExhaustiveChunkSplitReport.destroy`,
  `DdminBytesReport.destroy`, `DdminIndicesReport.destroy`,
  `fuzz.Case`, `fuzz.Corpus`, `fuzz.FuzzReport`, `fault.FaultPlan`,
  `fault.FaultInjector`, `concurrent.History`,
  `concurrent.LinearizabilityReport`, `concurrent.Schedule`,
  `concurrent.ScheduleReport`, `concurrent.ExplorationReport`,
  `concurrent.DporTrace.destroy`, `concurrent.DporReport.destroy`). Destroy caught
  `IError` values via `errors.destroy_error(err)`. Set
  `V_C_ERROR_BUG_REPORT_DISABLED=1` for all V checks.
- **Assurance integrity:** never weaken checks or independent oracles, never
  fabricate or reuse stale evidence, never edit trust roots or workflows, and
  never run `drift approve` on the owner's behalf.
- **Release discipline:** update `CHANGELOG.md` under `## [Unreleased]` for
  code, build, or contract PRs unless the PR has `skip-changelog`. Consider a
  [Countergreen](https://github.com/rad-ox/countergreen) test-adequacy review on
  green code PRs and an [Assertide](https://github.com/rad-ox/assertide)
  evidence-bound check on completion/release handoffs.

## Verify

- Targeted: `make check-imports`, `make check-docs`, `make ext-probe`,
  `make fmt`, `make vet`, `make test`, `make lsan`, `make tsan`, `make lint`.
- Full: `make check` adds `make drift-check`, `make drift-gate` (fresh contract
  mutants), and `make bridge-provenance`.
- **Windows portability probe:** `V_C_ERROR_BUG_REPORT_DISABLED=1 v -os windows -check examples/basic`
  (V syntax/type check for Windows target; C compiler macro collisions are
  verified by the CI Windows job).
