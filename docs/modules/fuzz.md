# Module `check.fuzz` (`import check.fuzz`)

**Priority:** P2 · **Layer:** 1 · **Error codes:** `40100..40199`

Bounded feedback-guided and mutational fuzzing driver, deduplicated in-memory
`Corpus`, deterministic zero-alloc byte `Mutator`, version-checked CRC32C-framed
`Case` persistence/replay, and deterministic ddmin crash minimization.

## Imports

`check`, `base.errors`, `memory`, `kernels.random`, `kernels.bits`.

## Error Codes (`40100..40199`)

```v
pub const err_invalid_config = 40101            // .invalid_input
pub const err_uninitialized = 40102             // .invalid_input
pub const err_invalid_input = 40103             // .invalid_input
pub const err_input_too_large = 40104           // .limit_exceeded
pub const err_corpus_full = 40105               // .limit_exceeded
pub const err_empty_corpus = 40106              // .invalid_input
pub const err_index_out_of_bounds = 40107       // .invalid_input
pub const err_buffer_too_small = 40108          // .invalid_input
pub const err_corrupt_case = 40109              // .corrupt
pub const err_target_version_mismatch = 40110   // .conflict
pub const err_limit_exceeded = 40111            // .limit_exceeded
pub const err_replay_non_reproducible = 40112   // .conflict
```

## Public API

### 1. `Target` & Honest Feedback Signal (Value Type, 0 Heap Allocations)

```v
pub enum TargetStatus {
	unset
	ok
	interesting
	crash
	invalid_rejected
}

pub struct TargetOutcome {
pub:
	status        TargetStatus
	coverage_hash u64
	error_code    int
}

pub type TargetFn = fn (input []u8, user_data voidptr) TargetOutcome

pub struct TargetConfig {
pub:
	target_id       u64
	target_version  u32
	max_input_bytes int
	func            TargetFn = unsafe { nil }
	user_data       voidptr
}

pub struct Target {
	id          u64
	ver         u32
	max_bytes   int
	func        TargetFn = unsafe { nil }
	user_data   voidptr
	initialized bool
}

pub fn new_target(cfg TargetConfig) !Target
pub fn (t Target) is_valid() bool
pub fn (t Target) target_id() u64
pub fn (t Target) target_version() u32
pub fn (t Target) max_input_bytes() int
```

- Requires `target_id != 0`, `target_version != 0`, `0 < max_input_bytes <= max_i32 - 57`
  (kept strictly below V 0.5.3's `max_i32` slice sentinel even after adding the
  56-byte frame overhead), and non-nil `func`.
- Returning `TargetOutcome{ status: .unset }` from `TargetFn` ALWAYS fails
  closed with `err_invalid_input` (`40103`) across `Case.replay`,
  `Case.minimize`, and `fuzz.run` (distinct from `.invalid_rejected`).

### 2. `Case` (Single-Owner Heap Container, Idempotent `destroy()`)

```v
pub enum CrashMatchPolicy {
	unset
	any_crash
	exact_error_code
}

pub struct MinimizeConfig {
pub:
	max_steps    int
	max_attempts int
	crash_match  CrashMatchPolicy
}

pub struct MinimizeStats {
pub:
	original_len     int
	minimized_len    int
	steps_succeeded  int
	attempts_run     int
	budget_exhausted bool
}

pub struct Case {
mut:
	data        []u8
	seed_val    check.Seed
	t_id        u64
	t_ver       u32
	cov_hash    u64
	cont_hash   u64
	crash_code  int
	initialized bool
}

pub fn new_case(input []u8, max_input_bytes int, seed check.Seed, target_id u64, target_version u32, coverage_hash u64, crash_error_code int) !Case
pub fn (c &Case) is_valid() bool
pub fn (c &Case) len() int
pub fn (c &Case) bytes() []u8
pub fn (c &Case) content_hash() u64
pub fn (c &Case) coverage_hash() u64
pub fn (c &Case) crash_error_code() int
pub fn (c &Case) seed() check.Seed
pub fn (c &Case) target_id() u64
pub fn (c &Case) target_version() u32
pub fn (c &Case) replay(target Target) !TargetOutcome
pub fn (c &Case) minimize(target Target, cfg MinimizeConfig) !(Case, MinimizeStats)
pub fn (c &Case) encoded_size() !int
pub fn (c &Case) encode_into(mut dst []u8) !int
pub fn decode_case(src []u8, max_input_bytes int) !Case
pub fn (mut c Case) destroy()
```

- **Payload upper bound:** `new_case`, `encoded_size`, `encode_into`, and
  `decode_case` reject actual payloads larger than `max_i32 - 57`
  (`2,147,483,590` bytes, `err_limit_exceeded`) so full encoded frames remain
  strictly below V 0.5.3's `max_i32` `array.slice` sentinel (`max_i32 - 1` max
  frame length); caller-supplied positive `max_input_bytes` ceilings above that
  cap are still accepted on `new_case` / `decode_case` when the actual payload
  fits. `new_target`, `new_corpus`, and `new_mutator` enforce `0 <
  max_input_bytes <= max_i32 - 57` on configuration (`err_invalid_config`).
- **Version-checked replay:** `Case.replay(target)` fails closed with
  `err_target_version_mismatch` if `c.target_id != target.target_id` or
  `c.target_version != target.target_version`, and with `err_input_too_large`
  if `c.len() > target.max_input_bytes`.
- **Deterministic binary framing (`encode_into` / `decode_case`):**
  52-byte little-endian header (`"CKFZ"`, version `u16(1)`, algo `u16`,
  `target_id u64`, `target_version u32`, `payload_len u32`, `crash_code i32`,
  `seed_lo u64`, `seed_hi u64`, `coverage_hash u64`) + payload bytes + trailing
  4-byte `kernels.bits.crc32c` over header + payload. Total frame length is
  checked in widened `u64` arithmetic (`52 + u64(payload_len) + 4 == u64(src.len)`)
  before narrowing or allocating, rejecting truncated frames, trailing garbage,
  or `0xffffffff` length attacks with `err_corrupt_case` (`40109`).
- **Deterministic crash minimization:** `minimize` first replays `c` against
  `target` and verifies `.crash` (and under `.exact_error_code`, that the
  replayed `error_code == c.crash_error_code()`), failing closed with
  `err_replay_non_reproducible` (`40112`) if baseline drifted or did not crash!
  Phase 0 tests empty `[]`, Phase 1 applies Zeller `ddmin` (circular complement
  resume + subset-on-stall for non-monotonic crashes, skipping redundant Phase 2
  single-byte scans once Phase 1 certifies 1-minimal deletion), and Phase 3
  reduces remaining bytes toward `0` (note: Phase 3 value reduction may expose
  additional deletions that are not re-run in Phase 1; targets must depend
  solely on input byte contents, not slice pointer/capacity/flags). It ALWAYS
  returns a freshly owned, independently destroyable `Case` (even when 0 shrink
  steps succeed) so destroying either `Case` never double-frees.

### 3. `Corpus` (Target-Bound Single-Owner Bounded Store, Idempotent `destroy()`)

```v
pub enum DedupPolicy {
	unset
	by_content
	by_coverage_and_content
}

pub struct CorpusConfig {
pub:
	target_id       u64 // required != 0
	target_version  u32 // required != 0
	max_entries     int
	max_input_bytes int
	max_total_bytes int
	dedup_policy    DedupPolicy
}

pub struct Corpus { ... }

pub fn new_corpus(cfg CorpusConfig) !Corpus
pub fn (mut c Corpus) add(input []u8, coverage_hash u64, seed check.Seed) !bool
pub fn (c &Corpus) is_valid() bool
pub fn (c &Corpus) target_id() u64
pub fn (c &Corpus) target_version() u32
pub fn (c &Corpus) max_input_bytes() int
pub fn (c &Corpus) len() int
pub fn (c &Corpus) cap() int
pub fn (c &Corpus) total_bytes() int
pub fn (c &Corpus) unique_coverage_count() int
pub fn (c &Corpus) at(index int) ![]u8
pub fn (c &Corpus) case_at(index int) !Case
pub fn (mut c Corpus) destroy()
```

- Bound to `(target_id, target_version)`, preventing cross-target dedup
  collisions. `new_corpus` enforces `0 < max_input_bytes <= max_i32 - 57`
  (`err_invalid_config`).
- Deduplication checks happen **before** capacity rejection: adding an already
  present duplicate to a full corpus returns `(false, no error)` cleanly
  without mutating state; adding a novel entry past `max_entries` fails closed
  with `err_corpus_full` (`40105`), and exceeding `max_total_bytes` fails
  closed with `err_limit_exceeded` (`40111`).

### 4. `Mutator` & `fuzz.run`

```v
pub enum MutationOp {
	unset
	bit_flip
	byte_flip
	interesting_int
	insert_bytes
	delete_bytes
	overwrite_splice
	swap_chunk
}

pub struct MutatorConfig {
pub:
	seed                   check.Seed
	max_input_bytes        int
	max_mutations_per_step int
}

pub struct MutationResult {
pub:
	out_len           int
	last_op           MutationOp
	mutations_applied int
}

pub struct Mutator { ... }

pub fn new_mutator(cfg MutatorConfig) !Mutator
pub fn (m Mutator) is_valid() bool
pub fn (mut m Mutator) next_into(input []u8, splice []u8, mut dst []u8) !MutationResult

pub enum MinimizePolicy {
	unset
	disabled
	enabled
}

pub enum CrashStopPolicy {
	unset
	stop_on_first
	continue_keep_first
}

pub struct RunConfig {
pub:
	seed                   check.Seed
	max_iterations         int
	max_mutations_per_step int
	minimize_policy        MinimizePolicy
	minimize               MinimizeConfig // required valid when .enabled; must be zeroed when .disabled
	crash_stop_policy      CrashStopPolicy
}

pub struct FuzzReport {
pub:
	iterations_run            int
	corpus_added              int
	dropped_interesting       int
	crashes_found             int
	invalid_rejected          int
	has_crash                 bool
	crash_iteration           int
	crash_seed                check.Seed
	crash_error_code          int
	original_crash_len        int
	minimized_crash_len       int
	minimize_budget_exhausted bool
pub mut:
	crash_case Case
}

pub fn (mut r FuzzReport) destroy()
pub fn run(target Target, mut corpus Corpus, cfg RunConfig) !FuzzReport
```

- `new_mutator` enforces `0 < max_input_bytes <= max_i32 - 57`
  (`err_invalid_config`), and `Mutator.next_into` copies splice ranges by index
  without constructing subslices on `splice`.
- `fuzz.run` verifies upfront that `corpus.target_id() == target.target_id()`,
  `corpus.target_version() == target.target_version()`,
  `corpus.max_input_bytes() <= target.max_input_bytes()`, and `corpus.len() > 0`.
- Constructs a `Mutator` internally from `cfg.seed` and `cfg.max_mutations_per_step`,
  pre-allocates two scratch buffers once before the loop, promotes `.interesting`
  or novel nonzero `coverage_hash` inputs, retains the **first** discovered
  crash in `FuzzReport.crash_case` (optionally minimizing it per
  `cfg.minimize_policy`), and frees any superseded buffers cleanly.

## Epistemic Limits

- In-process `TargetFn` reports crashes via structured `TargetStatus.crash`
  return values; hard process crashes (`SIGSEGV`, `SIGABRT`, V `panic`) kill
  the process directly and require an external out-of-process driver
  (`libFuzzer` / `AFL++` / subprocess supervisor) consuming exported `Case`
  frames.
- In-process `fuzz.run` uses caller-supplied `coverage_hash` feedback rather
  than compiler-injected LLVM SanitizerCoverage.
- Zero crashes after `N` iterations does **not** prove absence of bugs or
  security vulnerabilities.
