# check

[![CI](https://github.com/radoxv/check/actions/workflows/ci.yml/badge.svg)](https://github.com/radoxv/check/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![5 modules](https://img.shields.io/badge/modules-5-2ea44f.svg)](#modules)
[![GitHub Sponsors](https://img.shields.io/badge/Sponsor-rad--ox-ea4aaa?logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Explicit-policy verification and falsification library for **V**:
deterministic property testing and shrinking, bounded fuzzing and crash
minimization, named-point fault injection, bounded linearizability and
controlled concurrency scheduling, and IEEE 754 ULP/metamorphic numerical
testing.

- **Reproducible falsification, zero hidden globals:** every PRNG stream,
  generator, shrinker, mutator, fault plan, and concurrency schedule takes an
  explicit `check.Seed` and explicit budgets. Zero values and `.unset` policies
  fail closed.
- **Explicit epistemic boundary:** property testing, fuzzing, fault injection,
  controlled interleavings, and numerical comparisons **falsify defects quickly
  within bounded budgets**; they do **not** provide formal proof of bug
  absence, general liveness proofs, certification, or replace
  [DRIFT](https://github.com/rad-ox/drift) owner-approved behavioural contracts.
- **Dual memory mode (GC default & `-gc none`):** designed for both default
  GC and `-gc none`, targeting **0 leaks** under GCC ASan/LSan/UBSan
  (`make lsan`) and **0 data races** under ThreadSanitizer (`make tsan`).
- **Acyclic compiled import DAG:** [`radoxv/base`](https://github.com/radoxv/base),
  [`radoxv/memory`](https://github.com/radoxv/memory),
  [`radoxv/kernels`](https://github.com/radoxv/kernels), and root
  [`radoxv/tasks`](https://github.com/radoxv/tasks) are the **only** external
  runtime dependencies imported by `radoxv/check` (zero compiled imports of
  `tasks.*` submodules, `collections`, `codec`, `storage`, `flow`, `query`,
  `bench`, `inspect`, `simulation`, `ai`, or `drift_v`; note that `tasks`'s own
  `v.mod` declares `radoxv/collections` for its submodules, though `check` never
  imports or compiles `collections`).

## Installation

Add `check` and its pinned runtime dependencies (see
[`.github/workflows/ci.yml`](.github/workflows/ci.yml) `v_deps`) to your
`v.mod`:

```v
Module {
	name: 'my_app'
	version: '0.1.0'
	dependencies: [
		'https://github.com/radoxv/check',
		'https://github.com/radoxv/tasks',
		'https://github.com/radoxv/kernels',
		'https://github.com/radoxv/memory',
		'https://github.com/radoxv/base',
	]
}
```

## Quick Start

Sample reproducible values from an explicit seed, run a shrinking property,
inject a deterministic fault with a `base.clock.ManualClock`, and compare
IEEE 754 results with explicit ULP and `NaN`/`-0.0` rules.

```v
module main

import base.clock
import base.errors
import check
import check.fault
import check.numerics
import kernels.random

fn gen_i64_small(mut rng random.Rng, _ int, _ voidptr) !i64 {
	return check.sample_i64(mut rng, -1000, 1000, check.edge_weighted_bias(200)!)
}

fn shrink_i64_zero(cur i64, attempt int, _ voidptr) ?i64 {
	return check.shrink_i64_toward(cur, 0, attempt)
}

fn prop_abs_non_negative(v i64, _ voidptr) check.Verdict {
	abs_v := if v < 0 { -v } else { v }
	if abs_v < 0 {
		return check.verdict_fail(1)
	}
	return check.verdict_pass()
}

fn run() ! {
	seed := check.new_seed(42, 1, .xoshiro256ss_v1)!
	gen := check.new_gen[i64](gen_i64_small, unsafe { nil })!
	sh := check.new_shrinker[i64](shrink_i64_zero, unsafe { nil })!

	mut prop_rep := check.run_property[i64](check.PropertyConfig{
		seed:                seed
		cases:               128
		max_discards:        16
		min_size:            0
		max_size:            64
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    32
		max_shrink_attempts: 256
		value_lifetime:      .value_pod
	}, gen, prop_abs_non_negative, sh, unsafe { nil }, unsafe { nil })!
	defer {
		prop_rep.destroy()
	}
	assert prop_rep.passed && prop_rep.cases_run == 128

	wall := clock.parse('2026-01-01T00:00:00Z')!
	mut mclk := clock.new_manual_clock(wall, 1000)!
	defer {
		mclk.destroy()
	}
	mut inj := fault.seeded(fault.PlanConfig{
		seed:                 seed
		max_points:           4
		max_rules:            4
		max_trace:            8
		unknown_point_policy: .pass_through
		clock:                mclk.monotonic_source()!
	})!
	defer {
		inj.destroy()
	}
	inj.fail_next('io.write', fault.fail_error(50001, .unavailable)!)!
	f, hit := inj.check('io.write')!
	assert hit && f.error_code == 50001

	tol := numerics.tol_abs_or_ulp(1e-12, 2)!
	cmp := numerics.compare(1.0, 1.0, tol, numerics.strict_ieee_mode())!
	assert cmp.passed && cmp.ulp.distance == 0
}

fn main() {
	run() or {
		errors.destroy_error(err)
		eprintln('check quick start failed')
		exit(1)
	}
}
```

See the [runnable example](examples/basic/main.v) for a tour across all five
surfaces: property & stateful model shrinking, bounded fuzzing & crash
minimization, fault injection with `base.clock.ManualClock`, bounded
linearizability & controlled concurrency schedules, and ULP/metamorphic
numerical verification.

## Modules

Root module `check.v` (`import check`) exposes `check.version` alongside four
submodules (five ecosystem surfaces total, zero `vlib` name shadowing):

| Module | Import | Use it for |
| --- | --- | --- |
| [Check](docs/modules/check.md) | `import check` | Reproducible `Seed`, explicit-bias `Gen[T]`, bounded `Shrinker[T]`, `run_property` / `property`, and state-aware `run_model` with counterexample minimization |
| [Fuzz](docs/modules/fuzz.md) | `import check.fuzz` | Bounded deduplicated `Corpus`, deterministic `Mutator`, version-checked `Case` binary encoding/replay/minimization, and feedback-guided `fuzz.run` |
| [Fault](docs/modules/fault.md) | `import check.fault` | Deterministic `FaultPlan`, thread-safe named-point `FaultInjector`, virtual-clock `delay_ns` / `partial_io` / `corrupt_bytes` / `oom` faults, and `FaultReport` traces |
| [Concurrent](docs/modules/concurrent.md) | `import check.concurrent` | Bounded Wing-Gong-Lowe linearizability checker (`History`, `Operation`, `Model`, `Counterexample`), self-contained `Schedule` / PCT runner with `ManualClock`, and real multi-threaded `run_stress` via `tasks.TaskGroup` |
| [Numerics](docs/modules/numerics.md) | `import check.numerics` | Explicit `NumericMode` (`NaN`, `Inf`, `-0.0`, subnormals), overflow-safe `Tolerance` rules, exact IEEE 754 `UlpDistance`, compensated `Oracle` comparisons, ill-conditioned stress corpora, and metamorphic checks |

**Scope boundaries:** `DRIFT` remains an external contract/assurance tool,
`bench` belongs to `radoxv/bench`, and `inspect` / `build` / `spec` belong to
`radoxv/inspect`.

## Documentation

- [Architecture and acyclic DAG](docs/architecture.md) · [API design](docs/api-design.md)
- [Ownership, lifetime (`-gc none`), concurrency, and error atomicity](docs/ownership-lifetime.md) · [Mathematical laws](docs/laws.md)
- [DRIFT contracts](docs/contract.md) · [Testing](docs/testing.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md)
- [Release checklist](docs/release.md)

## Verification & Development

Machine-readable toolchain, dependency, linter, and DRIFT pins live in
[`.v-version`](.v-version), [`tools/v-commit`](tools/v-commit),
[`.github/workflows/ci.yml`](.github/workflows/ci.yml) (`v_deps`),
[`vlint.toml`](vlint.toml), and
[`tools/drift/cli-version`](tools/drift/cli-version)
(5 contracts / 50 cases). Install `radoxv/base`, `radoxv/memory`,
`radoxv/kernels`, and `radoxv/tasks` in `~/.vmodules` or as sibling checkouts.

```sh
make check   # imports, docs and Quick Start, external probe, fmt, vet, tests,
             # ASan/LSan/UBSan, TSan, lint, DRIFT with mutants, bridge provenance
make package # reproducible source archive and SHA256SUMS in .build/dist
```

[Organization CI](https://github.com/radoxv/.github) runs documentation checks,
native Linux and Windows tests, and Linux sanitizer and lint checks. The lint
job resolves the latest release compatible with `vlint.toml`. `make lsan` tests
all modules and examples under `-gc none`; `make tsan` tests thread-safe fault
injection and concurrent history/stress suites. The local DRIFT gate is
separate from ordinary CI and requires owner approval on `.drift/`.

## Community

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- [Sponsor development](https://github.com/sponsors/rad-ox)

Released under the [MIT License](LICENSE).
