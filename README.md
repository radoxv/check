# check

[![CI](https://img.shields.io/github/actions/workflow/status/radoxv/check/ci.yml?branch=main&label=CI&style=flat-square)](https://github.com/radoxv/check/actions/workflows/ci.yml)
![V 0.5.3](https://img.shields.io/badge/V-0.5.3-5D87BF?style=flat-square)
[![License: MIT](https://img.shields.io/badge/license-MIT-455A64?style=flat-square)](LICENSE)
[![Sponsor](https://img.shields.io/badge/sponsor-rad--ox-EA4AAA?style=flat-square&logo=githubsponsors)](https://github.com/sponsors/rad-ox)

Deterministic testing and falsification library for V: property testing with
shrinking, bounded fuzzing, named-point fault injection, concurrency history
checks, and IEEE-754 ULP numerical comparisons.

- **Seeded and repeatable:** every generator, shrinker, mutator, fault plan, and schedule takes a `check.Seed` and bounded step/case limits instead of global RNG state.
- **Default GC and `-gc none`:** uses plain function pointers plus borrowed `voidptr` (no capturing closures); Linux CI runs ASan/LSan/UBSan and TSan.
- **Direct dependencies only:** imports `base`, `memory`, `kernels`, and root `tasks` (never `tasks.*` submodules or `collections`).

## Installation

Add `check` and its direct dependencies to your `v.mod` (exact tested refs including transitive deps live in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)):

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

For verified multi-module installation from pinned release tarballs, see the
[organization distribution guide](https://github.com/radoxv/.github/blob/main/README.md#ecosystem-bill-of-materials-bom-and-clean-room-smoke-test)
([`ecosystem/versions.json`](https://github.com/radoxv/.github/blob/main/ecosystem/versions.json)
and [`tools/bootstrap_vmodules.py`](https://github.com/radoxv/.github/blob/main/tools/bootstrap_vmodules.py)).

## Quick Start

Run a seeded shrinking property and compare two floats under an explicit ULP
and `NaN`/`-0.0` policy:

```v
module main

import base.errors
import check
import check.numerics
import kernels.random

fn gen_small(mut rng random.Rng, _ int, _ voidptr) !i64 {
	return check.sample_i64(mut rng, -1000, 1000, check.edge_weighted_bias(200)!)
}

fn shrink_zero(cur i64, attempt int, _ voidptr) ?i64 {
	return check.shrink_i64_toward(cur, 0, attempt)
}

fn prop_abs_non_negative(v i64, _ voidptr) check.Verdict {
	abs_v := if v < 0 { -v } else { v }
	return if abs_v < 0 { check.verdict_fail(1) } else { check.verdict_pass() }
}

fn run() ! {
	seed := check.new_seed(42, 1, .xoshiro256ss_v1)!
	gen := check.new_gen[i64](gen_small, unsafe { nil })!
	sh := check.new_shrinker[i64](shrink_zero, unsafe { nil })!

	mut rep := check.run_property[i64](check.PropertyConfig{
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
		rep.destroy()
	}
	assert rep.passed && rep.cases_run == 128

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

See [`examples/basic/main.v`](examples/basic/main.v) for all five modules
(including stateful model shrinking, fuzzing, `ManualClock` fault injection,
and linearizability checks, verified leak-free with `make lsan`).

## Modules

| Module | Import | Summary |
| :--- | :--- | :--- |
| [Check](docs/modules/check.md) | `import check` | `Seed`, `Gen[T]`, `Shrinker[T]`, Zeller `ddmin_bytes` / `ddmin_indices`, `run_property`, stateful `run_model`, and deterministic exhaustive small-alphabet, pair, and chunk-split combinators |
| [Fuzz](docs/modules/fuzz.md) | `import check.fuzz` | Bounded deduplicated `Corpus`, deterministic `Mutator`, binary `Case` replay/minimization, and `fuzz.run` |
| [Fault](docs/modules/fault.md) | `import check.fault` | `FaultPlan`, thread-safe named-point `FaultInjector`, virtual-clock delays, partial I/O, corruption, and OOM faults |
| [Concurrent](docs/modules/concurrent.md) | `import check.concurrent` | Bounded linearizability checker (`History`, `Operation`, `Model`, `Counterexample`), PCT `Schedule` runner, Source-DPOR + Sleep Sets `explore_dpor` / `replay_dpor_trace`, and threaded `run_stress` |
| [Numerics](docs/modules/numerics.md) | `import check.numerics` | `NumericMode`, `Tolerance`, IEEE-754 `UlpDistance`, compensated `Oracle` comparisons, and metamorphic checks |

## Scope & Limits

- **Falsification, not proof:** bounded property tests, fuzzing, and schedule sampling find bugs quickly within a budget; they do not prove bug absence, liveness, or replace owner-approved [DRIFT](https://github.com/rad-ox/drift) contracts.
- **No benchmarking or static analysis:** benchmarks live in `radoxv/bench`; AST/spec tooling lives in `radoxv/inspect`.

## Documentation

- [Architecture & Import DAG](docs/architecture.md) · [API Design](docs/api-design.md)
- [Ownership, Lifetime & Concurrency](docs/ownership-lifetime.md) · [Mathematical Laws](docs/laws.md)
- [Behaviour Contracts (DRIFT)](docs/contract.md) · [Testing](docs/testing.md) · [Governance](docs/governance.md) · [Evidence](docs/evidence.md) · [Release Checklist](docs/release.md)

## Verification & Development

Pins live in [`.v-version`](.v-version), [`tools/v-commit`](tools/v-commit),
[`vlint.toml`](vlint.toml), [`tools/drift/cli-version`](tools/drift/cli-version),
and [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (5 contracts / 60
cases). Install dependencies in `~/.vmodules` or as sibling
checkouts.

```sh
V_C_ERROR_BUG_REPORT_DISABLED=1 make check   # full local verification gate
make package                                  # reproducible source archive and SHA256SUMS in .build/dist
```

<details>
<summary>Individual verification targets</summary>

`make check-imports`, `make check-docs`, `make ext-probe`, `make fmt`, `make vet`, `make test`, `make lsan`, `make tsan`, `make lint`, `make drift-check`, `make drift-gate`, and `make bridge-provenance`.

</details>

Shared CI in [`radoxv/.github`](https://github.com/radoxv/.github) runs docs
checks, native Linux/Windows tests, Linux ASan/LSan/UBSan and TSan checks,
`vlint`, and DRIFT schema validation. The mutation-backed DRIFT gate runs
locally and on protected releases.

## Community & Support

- [Contributing](https://github.com/radoxv/.github/blob/main/CONTRIBUTING.md) · [Code of Conduct](https://github.com/radoxv/.github/blob/main/CODE_OF_CONDUCT.md)
- [Support](https://github.com/radoxv/.github/blob/main/SUPPORT.md) · [Security reporting](.github/SECURITY.md) · [Changelog](CHANGELOG.md)
- Sponsor development on GitHub Sponsors: [rad-ox](https://github.com/sponsors/rad-ox)

## License

MIT — see [`LICENSE`](LICENSE).
