# Architecture — `radoxv/check`

`radoxv/check` closes Phase 02 (Core / Infra) of the V6 ecosystem DAG by
providing five explicit-policy verification and falsification surfaces (`check`,
`check.fuzz`, `check.fault`, `check.concurrent`, `check.numerics`) depending
**exclusively** on `radoxv/base` (`v0.2.4`), `radoxv/memory` (`v0.2.0`),
`radoxv/kernels` (`v0.3.0`), and root `radoxv/tasks` (`v0.2.0`) plus V 0.5.3
`vlib` and OS/C ABI, with zero cycles.

## 1. Repository Layout

Root-level V module layout (`v.mod` with `name: 'check'` at repository root
alongside `check.v` and four submodule directories) ensures identical import
paths (`import check`, `import check.fuzz`, `import check.fault`,
`import check.concurrent`, `import check.numerics`) inside the repository and
from external `VMODULES` consumers (verified by `make ext-probe`). None of the
four submodule names collide with V's `vlib` top-level modules (verified by
`vlint`'s `build-submodule-vlib-conflict` rule).

```text
check.v                           # Layer 0: root module `check` version, error codes, Seed
gen.v                             # Layer 0: Gen[T], EdgeBias, unbiased samplers
shrink.v                          # Layer 0: Shrinker[T], deterministic primitive/byte shrinkers
property.v                        # Layer 0: Verdict, PropertyConfig, PropertyReport[T], run_property, property
model.v                           # Layer 0: state-aware run_model with restarts, coverage counters, sequence shrinking
exhaustive.v                      # Layer 0: deterministic zero-alloc exhaustive small-alphabet, pair, and chunk-split combinators
fuzz/                             # Layer 1: `check.fuzz` (Target, Corpus, Case, Mutator, fuzz.run)
fault/                            # Layer 1: `check.fault` (FaultPlan, FaultInjector, PointId, TriggerCap, Failure, FaultReport)
concurrent/                       # Layer 1: `check.concurrent` (History[I, O], Operation[I, O], Model[S, I, O], WGL checker, Schedule/PCT, run_stress)
numerics/                         # Layer 1: `check.numerics` (NumericMode, Tolerance, UlpDistance, Oracle, ErrorReport, metamorphic)
docs/
  architecture.md                 # This document
  api-design.md                   # Design Standard 0.2 conventions and review checklist
  ownership-lifetime.md           # GC default & -gc none ownership, thread safety, error atomicity
  laws.md                         # Mathematical laws and independent oracles per module
  contract.md                     # DRIFT 0.3 assurance boundary
  testing.md                      # Verification strategy (unit, laws, LSan, TSan, vlint, DRIFT)
  governance.md                   # Owner-controlled DRIFT governance activation
  evidence.md                     # Evidence capture and reproducibility
  release.md                      # Release and packaging checklist
  modules/                        # Per-module public API & invariant specs (5 files)
.drift/
  config.toml                     # Area configuration (owner approval required)
  profiles/check-api@1.toml       # Typed domain profile
  contracts/check-*.toml          # 5 behavioural contracts (1 per surface)
vlint.toml                        # Fail-closed schema v2 policy (gc_none = true, all semantic rules)
examples/basic/                   # Compilable runnable tour across all 5 surfaces
tools/                            # Dev-only scripts, tools/v-commit, and tools/drift/ (bridge, tests, runners)
```

## 2. Strictly Acyclic Phase-02 DAG (External & Internal)

Production runtime imports flow strictly downward and are audited by
`python3 tools/check_imports.py` (which enforces both `v.mod` dependency
allow-lists and per-module import allow-lists):

```text
radoxv/check (compiled runtime import closure):
  Layer 1:  check.fuzz       ──► check, base.errors, memory, kernels.{random,bits}
            check.fault      ──► check, base.{errors,context}, memory, kernels.random, vlib:{sync,sync.stdatomic}
            check.concurrent ──► check, base.{errors,clock,context}, memory, kernels.random, tasks (root ONLY), vlib:{sync,sync.stdatomic,time}
            check.numerics   ──► base.errors, kernels.{,numeric}, vlib:{math}
  Layer 0:  check            ──► base.errors, memory, kernels.random, vlib:{math}

Allowed external runtime dependencies:
  radoxv/tasks   (v0.2.0, root module only) ──► radoxv/memory, radoxv/base
  radoxv/kernels (v0.3.0)                   ──► radoxv/memory, radoxv/base
  radoxv/memory  (v0.2.0)                   ──► radoxv/base
  radoxv/base    (v0.2.4)                   ──► vlib only
```

### Compiled Import Closure vs Package Manifest Closure
In `radoxv/tasks` (`v0.2.0`), root `tasks.v` (`Scope`, `Task[T]`, `TaskGroup`)
imports only `base.errors`, `base.context`, `memory`, `sync`, and `time`. By
contrast, `tasks`'s own submodules (`tasks.workers`, `tasks.actors`, etc.)
import `collections.*`, so `tasks/v.mod` lists `radoxv/collections`.
`check.concurrent` imports **only** root `tasks` (enforced by
`FORBIDDEN_PREFIXES` in `tools/check_imports.py`), so the **compiled module
closure** of `radoxv/check` never imports or compiles `collections` (verified
by CI `v_deps` without `collections`), even though a package-manifest resolver
reading `tasks/v.mod` may fetch `collections` as a repository dependency of
`tasks`.

### Runtime vs Dev Separation

| Relation kind | Artifacts | Enters runtime DAG? |
|---|---|---|
| `runtime_import` | Edges shown above (`check`, `check.*`, `base.*`, `memory`, `kernels.*`, root `tasks`, audited `vlib`) | Yes |
| `test_import` | `*_test.v` and `*_laws_test.v` across root and all 4 submodules | No (test build only) |
| `tool` | `tools/*.py`, `vlint`, `drift`, `tools/drift/bridges/drift_v`, `tools/drift/tests/` | No |
| `concept` | Ecosystem links to deferred `simulation`, `bench`, `inspect` | No |

## 3. Key Architectural Decisions

### A. Epistemic Honesty and Scope Boundaries
- **`check` is a falsification and differential-oracle toolkit, not a prover:**
  passing N property tests, fuzz iterations, fault plans, bounded
  linearizability searches, or numerical samples increases confidence by
  failing to falsify within explicit budgets; it does **not** prove universal
  correctness, absence of bugs, liveness/fairness under all OS schedulers, or
  safety certification.
- **Explicit non-goals (owned elsewhere):**
  - **DRIFT** remains the external contract/assurance tool and sole source of
    owner-approved behaviour. `check` never imports `drift_v` in production.
  - **`bench`** belongs to the separate `radoxv/bench` repository.
  - **`inspect` / `build` / `spec`** belong to the future `radoxv/inspect`
    repository.

### B. Self-Contained `check.concurrent` Without `simulation`
The historical V6 registry listed a conceptual dependency from
`check.concurrent` to `simulation` (Phase 07, deferred). `check.concurrent` is
implemented completely self-contained:
1. Bounded Wing-Gong-Lowe (WGL) iterative DFS linearizability verification over
   recorded `History[I, O]` intervals and pure value models `Model[S, I, O]`.
2. Cooperative deterministic schedule exploration (`round_robin`,
   `random_seeded`, and Burckhardt et al. `pct_bug_depth`) backed directly by
   `base.clock.ManualClock`.
3. Real OS-thread contention stress testing (`run_stress`) backed by root
   `tasks.TaskGroup` with start-barrier synchronization and unconditional join.

### C. Zero Hidden Globals, Zero Capturing Closures, Zero Interface Boxing
Under V 0.5.3 `-gc none`, capturing closures and value-to-interface parameter
boxing allocate heap closures/wrappers via `memdup` and leak. Every callback
seam in `radoxv/check` uses plain function pointers paired with caller-supplied
`user_data voidptr` (`SampleFn[T]`, `ShrinkFn[T]`, `PropertyFn[T]`, `TargetFn`,
`StepFn`, `ActorStepFn`, `ScalarOracleFn`), and every bounded container uses
pre-allocated flat arrays with explicit capacity caps verified through
`memory.check_array_metadata_cap`.

### D. Stable Disjoint Error Code Ranges
Every error is constructed via `base.errors.new_literal(code, category, '...')`
(0 heap string leaks under `-gc none`) using disjoint module ranges:

| Module | Local code range |
|---|---|
| `check` | `40000..40099` |
| `check.fuzz` | `40100..40199` |
| `check.fault` | `40200..40299` |
| `check.concurrent` | `40300..40399` |
| `check.numerics` | `40400..40499` |

## 4. Module Specifications

- [check](modules/check.md) · [fuzz](modules/fuzz.md) · [fault](modules/fault.md)
- [concurrent](modules/concurrent.md) · [numerics](modules/numerics.md)
- [Ownership & Lifetime](ownership-lifetime.md) · [Mathematical Laws](laws.md) · [API Design Guidelines](api-design.md)
