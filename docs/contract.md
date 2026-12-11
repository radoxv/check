# Behaviour Contracts (DRIFT) — `radoxv/check`

DRIFT schema 0.3 is the sole authoritative behaviour contract layer for
`radoxv/check`. Configuration lives in `.drift/config.toml`, the typed domain
profile in `.drift/profiles/check-api@1.toml`, and 5 per-surface contracts in
`.drift/contracts/check-*.toml`. README and `docs/` explain design intent;
approved DRIFT contracts define verified behaviour.

## Contract Inventory

| Contract ID | Surface | `bind.code` scope | Cases |
| --- | --- | --- | --- |
| `check-core` | `check` | `*.v` (root module sources, unit tests, and law tests) | 10 |
| `check-fuzz` | `check.fuzz` | `fuzz/**` | 10 |
| `check-fault` | `check.fault` | `fault/**` | 10 |
| `check-concurrent` | `check.concurrent` | `concurrent/**` | 10 |
| `check-numerics` | `check.numerics` | `numerics/**` | 10 |

All `bind.code` scopes are strictly disjoint and cover every production source,
unit test, and law test across all five modules.

## Assurance Rules

- **No self-approval:** `.drift/config.toml` and `.drift/contracts/check-*.toml`
  are drafted without `[approval]` blocks; only the repository owner runs
  `drift approve`.
- **Real SUT execution:** Every driver in `tools/drift/tests/check_*_drift_test.v`
  imports qualified production modules (`import check`, `import check.fuzz`,
  `import check.fault`, `import check.concurrent`, `import check.numerics`),
  executes real production operations on fresh local instances, and records
  actual observed outputs (including fixed-width hex tokens for full-width
  seeds, bit patterns, and ULP distances so bridge numeric epsilon cannot mask
  exact bit or `u64` invariants), numeric error codes, and `base.errors.Code`
  category names.
- **Scoped epistemic claims:** `verified` proves observed expectations against
  the configured profile and driver; `killed` proves contract-mutant
  sensitivity, not full implementation mutation coverage. Property testing,
  fuzzing, fault injection, and bounded linearizability checks remain
  falsification tools and do not replace DRIFT contracts or formal proofs.
- **No DRIFT in production:** `drift_v` is strictly forbidden from production
  and native test code by `python3 tools/check_imports.py`.
