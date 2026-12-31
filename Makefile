SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
export V_C_ERROR_BUG_REPORT_DISABLED := 1

# Verified compiler baseline is pinned in .v-version and tools/v-commit.
# If bootstrapping a local compiler archive under .toolchain/v, verify its
# SHA-256 before extraction and remove .toolchain/v/AGENTS.md after unzipping.
V ?= $(or $(wildcard .toolchain/v/v),$(shell command -v v))
VLINT ?= $(shell command -v vlint)
DRIFT ?= $(shell command -v drift)
VERSION := $(shell sed -n "s/^[[:space:]]*version: '\(.*\)'[[:space:]]*$$/\1/p" v.mod)
EPOCH := $(shell git log -1 --format=%ct 2>/dev/null || date +%s)
OUT ?= .build/dist
BIN ?=
MODULE_DIRS := fuzz fault concurrent numerics
FMT_TARGETS := $(wildcard *.v) $(MODULE_DIRS) examples
VMOD_ROOT := $(CURDIR)/.build/vmodules
VMODULES_PATH := $(VMOD_ROOT):$(shell dirname '$(CURDIR)'):$(HOME)/.vmodules

COVERAGE_FILES := check.v concurrent/concurrent.v concurrent/dpor.v concurrent/schedule.v \
	concurrent/stress.v ddmin.v exhaustive.v fault/fault.v fuzz/fuzz.v gen.v model.v \
	numerics/numerics.v property.v shrink.v

.PHONY: vmod-shim test coverage fmt vet lsan tsan lint check-imports check-docs ext-probe drift-check drift-gate bridge-provenance check package clean

vmod-shim:
	@mkdir -p '$(VMOD_ROOT)'
	@ln -sfn '$(CURDIR)' '$(VMOD_ROOT)/check'

test: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/test.py

coverage: vmod-shim
	rm -rf -- .build/cover
	mkdir -p .build/cover
	V_C_ERROR_BUG_REPORT_DISABLED=1 VMODULES='$(VMODULES_PATH)' '$(V)' -coverage .build/cover test $(wildcard *_test.v) $(MODULE_DIRS)
	'$(V)' cover --json .build/cover/report.json .build/cover
	@expected=(); for file in $(COVERAGE_FILES); do \
		path=$$(realpath -e -- "$$file"); expected+=(--expect "$$path"); \
	done; python3 tools/check_v_coverage.py .build/cover/report.json --fail-under 60 "$${expected[@]}"

fmt:
	'$(V)' fmt -verify $(FMT_TARGETS)

vet: vmod-shim
	@mapfile -t v_files < <(find . \( -path './tools' -o -path './.build' -o -path './.vendor' -o -path './.drift*' -o -path './.toolchain' \) -prune -o -type f -name '*.v' -print | sed 's|^\./||' | sort); \
	if [ "$${#v_files[@]}" -eq 0 ]; then echo "no .v files found" >&2; exit 1; fi; \
	out=$$(VMODULES='$(VMODULES_PATH)' '$(V)' vet "$${v_files[@]}" 2>&1); \
	if [ -n "$$out" ]; then echo "$$out" >&2; exit 1; fi

# Compile and run every module test binary AND public example directly under
# -gc none + ASan/LSan/UBSan to verify 0 leaks without instrumenting vtest.
lsan: vmod-shim
	@mkdir -p .build/lsan
	@mapfile -t test_files < <(find . \( -path './tools' -o -path './.build' -o -path './.vendor' -o -path './.drift*' -o -path './.toolchain' \) -prune -o -type f -name '*_test.v' -print | sed 's|^\./||' | sort); \
	if [ "$${#test_files[@]}" -eq 0 ]; then echo "no *_test.v files found" >&2; exit 1; fi; \
	for f in "$${test_files[@]}"; do \
		slug="$${f%.v}"; \
		slug="$${slug//\//_}"; \
		out=".build/lsan/$$slug"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$f"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out"; \
	done
	@shopt -s nullglob; examples=(examples/*/main.v); \
	if [ "$${#examples[@]}" -eq 0 ]; then echo "no examples/*/main.v files found" >&2; exit 1; fi; \
	for f in "$${examples[@]}"; do \
		dir="$${f%/main.v}"; \
		out=".build/lsan/$${dir//\//_}"; \
		echo "[lsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$out" "$$dir"; \
		ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 \
		UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$out" >/dev/null; \
	done

# Thread-safe fault injection and concurrent history/stress suites under GCC ThreadSanitizer (-gc none).
# Disable ASLR for GCC TSan's shadow memory.
TSAN_TESTS := fault/fault_test.v fault/fault_laws_test.v \
	concurrent/concurrent_test.v concurrent/concurrent_laws_test.v

tsan: vmod-shim
	@mkdir -p .build/tsan
	@for f in $(TSAN_TESTS); do \
		slug="$${f%.v}"; \
		out=".build/tsan/$${slug//\//_}"; \
		echo "[tsan] $$f"; \
		VMODULES='$(VMODULES_PATH)' '$(V)' -nocache -skip-running -gc none -cc gcc -cflags '-O0 -fsanitize=thread' -o "$$out" "$$f"; \
		TSAN_OPTIONS=halt_on_error=1 setarch "$$(uname -m)" -R "$$out"; \
	done

# Verify external VMODULES consumer can import check + all 4 submodules,
# compile AND execute cleanly under both default GC and -gc none + ASan/LSan/UBSan.
ext-probe: vmod-shim
	@tmp='$(CURDIR)/.build/ext-probe.'$$$$; mkdir "$$tmp"; \
	trap 'rm -rf "$$tmp"' EXIT; \
	printf 'module main\nimport base.clock\nimport base.errors\nimport check\nimport check.fuzz\nimport check.fault\nimport check.concurrent\nimport check.numerics\nfn probe_seq_cb(_ []u8, _ voidptr) check.Verdict { return check.verdict_pass() }\nfn probe_pair_cb(_ []u8, _ []u8, _ voidptr) check.Verdict { return check.verdict_pass() }\nfn probe_chunk_cb(_ []u8, _ []int, _ voidptr) check.Verdict { return check.verdict_pass() }\nfn probe_ddmin_cb(cand []u8, _ voidptr) check.Verdict { mut st := 0; for b in cand { if st == 0 && b == u8(`A`) { st = 1 } else if st == 1 && b == u8(`B`) { return check.verdict_fail(72) } }; return check.verdict_pass() }\nfn probe_dpor_reset(_ check.Seed, _ voidptr) ! {}\nfn probe_dpor_step(actor int, _ int, _ &clock.ManualClock, _ voidptr) concurrent.DporStepResult { return concurrent.dpor_step_access(.completed, u64(actor + 1), .write) }\nfn probe_core_and_fuzz(s check.Seed) ! {\n\tassert check.version == \x27$(VERSION)\x27\n\tmut r := s.rng()!\n\t_ = check.sample_i64(mut r, -10, 10, check.uniform_bias())!\n\tmut alpha := []u8{len: 2}\n\talpha[0] = u8(`a`)\n\talpha[1] = u8(`b`)\n\tdefer { unsafe { alpha.free() } }\n\tseq_cfg := check.ExhaustiveSeqConfig{ min_len: 0, max_len: 3, max_cases: 16, budget_policy: .require_complete }\n\tmut srep := check.run_exhaustive_seq[u8](seq_cfg, alpha, probe_seq_cb, unsafe { nil })!\n\tassert srep.passed && srep.cases_run == 15\n\tsrep.destroy()\n\tmut dec := []u8{len: 3}\n\tdefer { unsafe { dec.free() } }\n\tdec_n := check.decode_exhaustive_seq_into[u8](seq_cfg, alpha, 5, mut dec)!\n\tassert dec_n == 2\n\tmut prep := check.run_exhaustive_pairs[u8](check.ExhaustivePairConfig{ min_len_a: 0, max_len_a: 2, min_len_b: 0, max_len_b: 2, max_cases: 64, budget_policy: .require_complete, order: .by_total_len }, alpha, probe_pair_cb, unsafe { nil })!\n\tassert prep.passed && prep.cases_run == 49\n\tprep.destroy()\n\tmut crep := check.run_exhaustive_chunk_splits[u8](check.ExhaustiveChunkSplitConfig{ min_cuts: 0, max_cuts: 1, max_cases: 8, budget_policy: .require_complete, split_policy: .non_empty_chunks }, alpha, probe_chunk_cb, unsafe { nil })!\n\tassert crep.passed && crep.cases_run == 2\n\tcrep.destroy()\n\tmut ddin := []u8{len: 16, init: u8(`.`)}\n\tddin[2] = u8(`A`)\n\tddin[13] = u8(`B`)\n\tdefer { unsafe { ddin.free() } }\n\tmut ddrep := check.ddmin_bytes(ddin, check.DdminConfig{ max_evals: 128, max_steps: 64, match_policy: .same_failure_code, dedup_policy: .exact_bounded, max_cache_entries: 64, max_cache_bytes: 4096 }, probe_ddmin_cb, unsafe { nil })!\n\tassert ddrep.is_one_minimal && ddrep.minimized_len == 2\n\tddrep.destroy()\n\tmut corp := fuzz.new_corpus(fuzz.CorpusConfig{ target_id: 1, target_version: 1, max_entries: 4, max_input_bytes: 32, max_total_bytes: 128, dedup_policy: .by_content })!\n\tmut seed_bytes := []u8{len: 3}\n\tseed_bytes[0] = 1\n\tseed_bytes[1] = 2\n\tseed_bytes[2] = 3\n\tif added := corp.add(seed_bytes, 0, s) {\n\t\tunsafe { seed_bytes.free() }\n\t\tcorp.destroy()\n\t\tassert added\n\t} else {\n\t\tunsafe { seed_bytes.free() }\n\t\tcorp.destroy()\n\t\treturn err\n\t}\n}\nfn probe_fault_and_concurrent(s check.Seed) ! {\n\twall := clock.parse(\x272026-01-01T00:00:00Z\x27)!\n\tmut mclk := clock.new_manual_clock(wall, 1000)!\n\tclk_src := mclk.monotonic_source() or {\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\tmut inj := fault.seeded(fault.PlanConfig{ seed: s, max_points: 4, max_rules: 4, max_trace: 8, unknown_point_policy: .pass_through, clock: clk_src }) or {\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\t_, hit := inj.check(\x27io.read\x27) or {\n\t\tinj.destroy()\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\tinj.destroy()\n\tassert !hit\n\tmut hist := concurrent.new_history[int, int](concurrent.HistoryConfig{ max_ops: 8, clock: clk_src, timestamp_mode: .sequence_counter }) or {\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\tif h := hist.record_invoke(0, 1) {\n\t\thist.record_return(h, 1) or {\n\t\t\thist.destroy()\n\t\t\tmclk.destroy()\n\t\t\treturn err\n\t\t}\n\t} else {\n\t\thist.destroy()\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\thist.destroy()\n\tmut dpor_rep := concurrent.explore_dpor(concurrent.DporConfig{ seed: s, actor_count: 3, max_steps: 6, max_schedules: 32, reduction: .dpor_sleep_sets, stop_policy: .explore_all, initial_wall: wall, initial_mono_ns: 0 }, probe_dpor_reset, concurrent.dpor_always_enabled, probe_dpor_step, unsafe { nil }, unsafe { nil }, unsafe { nil }) or {\n\t\tmclk.destroy()\n\t\treturn err\n\t}\n\tassert dpor_rep.passed && dpor_rep.schedules_run == 1\n\tdpor_rep.destroy()\n\tmclk.destroy()\n}\nfn probe() ! {\n\ts := check.new_seed(42, 1, .xoshiro256ss_v1)!\n\tprobe_core_and_fuzz(s)!\n\tprobe_fault_and_concurrent(s)!\n\tmode := numerics.strict_ieee_mode()\n\ttol := numerics.tol_ulp(1)!\n\trep := numerics.compare(1.0, 1.0, tol, mode)!\n\tassert rep.passed\n}\nfn main() {\n\tprobe() or {\n\t\terrors.destroy_error(err)\n\t\teprintln(\x27ext-probe failed\x27)\n\t\texit(1)\n\t}\n}\n' > "$$tmp/ext_probe.v"; \
	VMODULES='$(VMODULES_PATH)' '$(V)' -W -o "$$tmp/ext_gc" "$$tmp/ext_probe.v"; \
	"$$tmp/ext_gc"; \
	VMODULES='$(VMODULES_PATH)' '$(V)' -W -nocache -gc none -cc gcc -cflags '-O0 -fsanitize=address,leak,undefined' -o "$$tmp/ext_lsan" "$$tmp/ext_probe.v"; \
	ASAN_OPTIONS=detect_leaks=1:halt_on_error=1 LSAN_OPTIONS=exitcode=23 UBSAN_OPTIONS=halt_on_error=1:print_stacktrace=1 "$$tmp/ext_lsan"

lint:
	@test -n '$(VLINT)' || { echo 'vlint not found in PATH' >&2; exit 2; }
	'$(VLINT)' check-config --config vlint.toml .
	'$(VLINT)' --config vlint.toml --fail-on-warn --check-suppressions .

check-imports:
	python3 tools/check_imports.py

check-docs: vmod-shim
	V='$(V)' VMODULES='$(VMODULES_PATH)' python3 tools/check_docs.py --check-snippets

drift-check:
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	'$(DRIFT)' check .drift

drift-gate: bridge-provenance vmod-shim
	@test -n '$(DRIFT)' || { echo 'drift not found in PATH' >&2; exit 2; }
	@rm -rf .build/events .build/mut-events .build/resolved
	@mkdir -p .build/resolved .build/events .build/mut-events
	'$(DRIFT)' show .drift/contracts --as json --out .build/resolved >/dev/null
	'$(DRIFT)' mutants .drift/contracts --out .build/mutants.json >/dev/null
	VJOBS=1 VMODULES='$(VMODULES_PATH):$(CURDIR)/tools/drift/bridges' DRIFT_CLI='$(DRIFT)' \
		DRIFT_RESOLVED=.build/resolved DRIFT_EVENTS=.build/events \
		DRIFT_MUTANTS=.build/mutants.json DRIFT_MUTATION_EVENTS=.build/mut-events \
		'$(V)' -W -gc none test tools/drift/tests
	'$(DRIFT)' gate .drift/contracts --events .build/events \
		--mutants .build/mutants.json --mutation-events .build/mut-events --explain

bridge-provenance:
	sha256sum -c --quiet tools/drift/bridges/drift_v/PROVENANCE.sha256

check: check-imports check-docs ext-probe fmt vet test lsan tsan lint drift-check drift-gate bridge-provenance

package:
	tools/package.sh check '$(VERSION)' '$(EPOCH)' '$(OUT)' $(if $(BIN),'$(BIN)')

clean:
	rm -rf .build dist
