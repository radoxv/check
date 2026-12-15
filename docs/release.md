# Release Checklist — `radoxv/check`

1. Verify pinned V baseline (`.v-version`, `tools/v-commit`), pinned
   dependencies in `.github/workflows/ci.yml` (`radoxv/base@v0.2.4:base`,
   `radoxv/memory@v0.2.0:memory`, `radoxv/kernels@v0.3.0:kernels`,
   `radoxv/collections@v0.2.0:collections`, `radoxv/tasks@v0.2.0:tasks`), that
   shared CI resolves a compatible `vlint` release for `vlint.toml` schema v2,
   DRIFT revision (`tools/drift/revision`), and `attach_drift_evidence: true` in
   `.github/workflows/release.yml`.
2. Obtain owner approval on `.drift/config.toml` and all 5 contracts in
   `.drift/contracts/check-*.toml` (`drift approve`). Run `make check` and
   confirm `make lsan` (0 leaks), `make tsan` (0 data races), `make lint`
   (0 errors/warnings), `make ext-probe`, and `make drift-gate` (5/5 contracts
   verified, mutants killed) all pass locally, plus
   `v -os windows -check examples/basic`.
3. For release-phase DRIFT qualification, run
   `bash tools/drift/run-drift.sh release` with an owner-authenticated
   `tools/drift/cli.sha256` and verified `tools/drift/bridges/drift_v/PROVENANCE.sha256`.
4. Confirm GitHub Actions CI (`ci / ci-gate`) is green on both Linux and
   Windows (`run_windows: true`).
5. Harden repository controls:
   `tools/harden-github-repo.sh --repo radoxv/check --ci-check "ci / ci-gate" --topics "vlang,library,gc-none,testing,property-testing,fuzzing,fault-injection,concurrency" --discussions`
6. Verify `v.mod` / `check.version` parity and `CHANGELOG.md` release entry.
   Never claim formal verification, exhaustive bug absence, or safety
   certification from falsification suites. Perform an evidence-bound check
   (e.g. [Assertide](https://github.com/rad-ox/assertide)) on HEAD commits,
   CI runs, and DRIFT receipts before tagging.
7. Run `make package` and verify both inner and outer `SHA256SUMS` manifests in
   `.build/dist` before creating the annotated tag `v0.2.0` and publishing the
   GitHub Release.
