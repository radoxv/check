# Verification Strategy — `radoxv/check`

Verification separates native unit and mathematical-law suites, Linux
`-gc none` ASan/LSan/UBSan checks, GCC ThreadSanitizer concurrency checks,
static policy linting, documentation and import audits, external consumer
probes, Windows cross-check, and owner-controlled DRIFT contract gates.

## Verification Gates

| Command | Scope | Pass criterion |
| --- | --- | --- |
| `make check-imports` (`python3 tools/check_imports.py`) | All production `.v`, native `*_test.v`, and `examples/` | 0 import cycles, 0 forbidden dependencies (`collections`, `codec`, `storage`, `flow`, `query`, `bench`, `inspect`, `simulation`, `ai`, `drift_v`, `tasks.*` submodules), strictly allow-listed `base` + `memory` + `kernels` + root `tasks` + audited `vlib` |
| `make check-docs` | Version parity, Markdown links, DRIFT counts, all module docs, and README Quick Start | Documentation checks pass and Quick Start compiles under `-W -gc none -check` |
| `make ext-probe` | External `VMODULES` consumer importing `check` and all 4 submodules | Compiles and **executes** cleanly under both default GC and `-gc none` + ASan/LSan/UBSan (`0` leaks) |
| `make fmt` | Root `*.v`, all 4 submodule dirs, `examples/` | 0 formatting diffs (`v fmt -verify`) |
| `make vet` | Every `.v` file across root, submodules (including `*_test.v`), and `examples/` | 0 diagnostics (empty stdout and stderr) |
| `make test` (`python3 tools/test.py`) | Every `*_test.v` + `examples/**/main.v` (GC default) | All unit, boundary, negative, concurrency, model, and law suites pass; examples exit 0 |
| `make lsan` | Every `*_test.v` and `examples/*/main.v` compiled under `-gc none` + GCC ASan/LSan/UBSan | **0 leaks** (`LSAN_OPTIONS=exitcode=23`), 0 ASan/UBSan/UAF/OOB findings |
| `make tsan` | `fault/fault_test.v`, `fault/fault_laws_test.v`, `concurrent/concurrent_test.v`, `concurrent/concurrent_laws_test.v` under `-gc none` + GCC TSan with `setarch -R` | **0 data races** reported |
| `make lint` | `vlint` schema v2 config and semantic rules (`gc_none = true`, `v_version` matching `.v-version`) | 0 errors and **0 warnings** |
| `make drift-check` | `.drift/` config, profile, and 5 contracts | `drift check .drift` passes with 0 findings |
| `make drift-gate` | Local development DRIFT pilot (`bridge-provenance` + `tools/drift/tests/` + fresh contract mutants) | All 5 contracts `verified` and mutants `killed` (after owner approval; release uses `bash tools/drift/run-drift.sh release`) |
| `make bridge-provenance` | `tools/drift/bridges/drift_v/PROVENANCE.sha256` | All vendored bridge SHA-256 digests match |
| `V_C_ERROR_BUG_REPORT_DISABLED=1 v -os windows -check examples/basic` | Windows target V syntax/type check (C compiler macro collisions verified by CI Windows job) | 0 errors across root, submodules, and example |

## Required Test Categories per Module

Every module pairs unit/boundary/negative tests (`<mod>_test.v`) with
deterministic mathematical-law and independent-oracle tests
(`<mod>_laws_test.v`):

1. **Fail-closed boundaries & negative inputs:** zero values (`Struct{}`),
   `.unset` policy enums, invalid/unset seeds, inverted ranges (`low > high`),
   `min_i64`/`max_i64`/`max_u64` full-span bounds, zero/negative budgets,
   contradictory shrink configs, `.owned_drop` with nil `drop_fn`, oversized
   fuzz inputs, full corpus, corrupted CRC32C case frames, target version
   mismatches, invalid fault point names, unknown points under `.reject_unknown`,
   inverted operation intervals (`return_ts < invoke_ts`), incomplete ops under
   `.reject_incomplete`, histories exceeding `max_linearizability_ops`, and
   non-finite/negative numerical tolerances.
2. **Independent oracles & pinned seeds:** chi-squared uniformity checks on
   unbiased sampling, well-founded shrink progress verification, brute-force
   permutation linearizability oracle on small histories (`n <= 7`),
   `math.nextafter` ULP step oracle, exhaustive special-value truth table
   (`NaN`, `+-Inf`, `-0.0`, subnormals), and compensated analytical sum/dot
   oracles.
3. **Concurrency & TSan stress (`make tsan`):** concurrent `FaultInjector.check`
   sequence monotonicity and counter conservation; real multi-threaded
   `concurrent.run_stress` using `tasks.TaskGroup` checked for linearizability
   and zero data races.
4. **Manual-memory safety (`make lsan`):** every test and example (including
   `.owned_drop` heap-slice property shrinking, corpus/case minimization,
   fault plans/injectors, linearizability counterexamples, and schedule
   exploration) verified at **0 leaked bytes**.

## Epistemic Claim Boundaries

- Passing property tests, fuzzing runs, fault plans, controlled PCT schedules,
  bounded WGL searches, or numerical comparisons **falsifies defects within
  explicit budgets**; it does **not** prove universal correctness, bug absence,
  general liveness/fairness, or safety certification.
- In-process `check.fuzz` uses explicit caller-provided `coverage_hash`
  feedback rather than compiler-injected LLVM SanitizerCoverage.
- Ordinary CI is not the protected DRIFT release gate; see `docs/governance.md`.
