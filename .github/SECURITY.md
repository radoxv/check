# Security Policy

## Supported Versions

| Version | Supported |
| --- | --- |
| Latest release | Yes |

## Reporting a Vulnerability

Do not disclose vulnerabilities in public issues, discussions, or pull requests.
Use one of these private channels:

1. [GitHub Private Vulnerability Reporting](https://github.com/radoxv/check/security/advisories/new).
2. Email `rad-ox@users.noreply.github.com` with `[SECURITY] check` in the subject.

Include the affected version, OS and architecture, V version (`v version`),
a minimal reproduction, and the impact and conditions needed to trigger it.

## Security Model and Verification

- **Minimal acyclic dependencies.** All five modules depend exclusively on
  `radoxv/base`, `radoxv/memory`, `radoxv/kernels`, root `radoxv/tasks`,
  pinned V `vlib` (`.v-version`), and platform C ABI, enforced by
  `python3 tools/check_imports.py`.
- **Non-cryptographic verification PRNGs.** `check.Seed` and `kernels.random`
  provide reproducible simulation/testing PRNGs (`pcg32_v1`, `xoshiro256ss_v1`)
  only and must never be used for cryptographic keys, nonces, tokens, or
  authentication secrets.
- **Fail-closed defaults and bounded execution.** Zero values (`Struct{}`,
  `.unset`), invalid seeds, out-of-bounds ranges, oversized fuzz inputs,
  corrupted CRC32C case frames, unknown fault points (under `.reject_unknown`),
  inverted concurrency intervals, and unset numerical modes/tolerances fail
  closed with explicit error codes without partial mutation.
- **Manual-memory and concurrency safety.** `make lsan` verifies 0 leaks and
  0 ASan/UBSan findings under `-gc none`, `make tsan` verifies 0 data races
  under GCC ThreadSanitizer, and `make lint` enforces `vlint.toml` schema v2.
- **Offline verification.** The Makefile exports
  `V_C_ERROR_BUG_REPORT_DISABLED=1` so V compiler checks never upload compile
  snippets externally. `make bridge-provenance` checks the vendored MIT DRIFT
  V bridge against `tools/drift/bridges/drift_v/PROVENANCE.sha256`.

See the [release checklist](../docs/release.md) and [governance guide](../docs/governance.md)
for repository controls.
