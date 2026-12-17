# Module `check` (`import check`)

**Priority:** P0 · **Layer:** 0 (root module) · **Error codes:** `40000..40099`

Root module providing explicit-seed reproducibility (`Seed`), unbiased and
explicit-edge-weighted generators (`Gen[T]`), bounded deterministic shrinkers
(`Shrinker[T]`), property verification (`run_property`, `property`), and
state-aware model-based testing (`run_model`) with periodic restarts,
anti-vacuous transition tracking, and command-sequence minimization.

## Imports

`base.errors`, `memory`, `kernels.random`, `math`.

## Constants & Error Codes (`40000..40099`)

```v
pub const version = '0.3.1'
pub const seed_text_max_len = 49 // e.g. xoshiro256ss_v1:<16-hex>:<16-hex>
pub const max_exhaustive_alphabet_len = 4096
pub const max_exhaustive_seq_len = 65536
pub const max_exhaustive_cuts = 4096
pub const max_ddmin_input_len = 16777216
pub const max_ddmin_cache_entries = 1048576
pub const max_ddmin_cache_bytes = 268435456

pub const err_invalid_config = 40001       // .invalid_input
pub const err_uninitialized = 40002        // .invalid_input
pub const err_invalid_range = 40003        // .invalid_input
pub const err_invalid_input = 40004        // .invalid_input
pub const err_empty_domain = 40005         // .invalid_input
pub const err_limit_exceeded = 40006       // .limit_exceeded
pub const err_property_failed = 40007      // .conflict
pub const err_discards_exhausted = 40008   // .limit_exceeded
pub const err_buffer_too_small = 40009     // .invalid_input
pub const err_invalid_seed_text = 40010    // .invalid_input
pub const err_invalid_verdict = 40011      // .invalid_input
```

## Public API

### 1. Reproducible `Seed` (Value Type, 0 Heap Allocations)

Zero value `Seed{}` has algorithm `.unset` and fails closed on every fallible
operation (`err_uninitialized` `40002`). Constructing via `new_seed` or
`seed_from_u64` with `.unset` fails closed with `err_invalid_config` (`40001`).

```v
pub struct Seed {
	lo_val   u64
	hi_val   u64
	algo_val random.Algorithm
}

pub fn new_seed(lo u64, hi u64, algo random.Algorithm) !Seed
pub fn seed_from_u64(value u64, algo random.Algorithm) !Seed
pub fn parse_seed(text string) !Seed

pub fn (s Seed) is_valid() bool
pub fn (s Seed) lo() u64
pub fn (s Seed) hi() u64
pub fn (s Seed) algorithm() random.Algorithm
pub fn (s Seed) rng() !random.Rng
pub fn (s Seed) split() !(Seed, Seed)
pub fn (s Seed) derive(index u64) !Seed
pub fn (s Seed) format_hex_into(mut dst []u8) !int
```

- **Canonical wire token (`format_hex_into` / `parse_seed`):**
  `<algo>:<16-hex-lo>:<16-hex-hi>` where `<algo>` is `pcg32_v1` (42 bytes) or
  `xoshiro256ss_v1` (49 bytes = `seed_text_max_len`), strictly lowercase hex
  (`0-9a-f`) so `parse_seed` -> `format_hex_into` is an exact identity. Rejects
  undersized `dst` with `err_buffer_too_small`, and uppercase hex, malformed
  text, trailing garbage, wrong hex width, or unknown algorithm with
  `err_invalid_seed_text`.
- **Versioned domain-separated derivation (wrapping 64-bit SplitMix64):**
  - `derive(index)` mixes `(lo, hi, index)` with domain tag
    `0x6a09e667f3bcc908`.
  - `split()` derives left child with tag `0xbb67ae8584caa73b` and right child
    with tag `0x3c6ef372fe94f82b`, ensuring `split()` never aliases
    `derive(index)` for any `index`.
  - **PCG bit-63 equivalence note:** upstream `kernels.random` initializes
    `pcg32_v1` increment as `(hi << 1) | 1`, so two manually constructed
    `pcg32_v1` seeds with identical `lo` and `hi` differing solely in bit 63
    yield identical streams. `xoshiro256ss_v1` uses all 128 seed bits.

### 2. Generators (`Gen[T]`, `EdgeBias`, Unbiased Samplers)

```v
pub enum EdgePolicy {
	unset
	uniform_only
	edge_weighted
}

pub struct EdgeBias {
pub:
	policy        EdgePolicy
	edge_permille u16 // 0 when uniform_only; 1..500 when edge_weighted
}

pub fn uniform_bias() EdgeBias
pub fn edge_weighted_bias(permille u16) !EdgeBias
pub fn (b EdgeBias) validate() !

pub enum NonFiniteGenPolicy {
	unset
	finite_only
	include_specials
}

pub type SampleFn[T] = fn (mut random.Rng, int, voidptr) !T

pub struct Gen[T] {
	sample_fn   SampleFn[T] = unsafe { nil }
	user_data   voidptr
	initialized bool
}

pub fn new_gen[T](sample_fn SampleFn[T], user_data voidptr) !Gen[T]
pub fn (g Gen[T]) is_valid() bool
pub fn (g Gen[T]) sample(seed Seed, size int) !T
pub fn (g Gen[T]) sample_from(mut rng random.Rng, size int) !T

pub fn sample_i64(mut rng random.Rng, low i64, high i64, bias EdgeBias) !i64
pub fn sample_u64(mut rng random.Rng, low u64, high u64, bias EdgeBias) !u64
pub fn sample_bool(mut rng random.Rng) !bool
pub fn sample_f64(mut rng random.Rng, low f64, high f64, nf NonFiniteGenPolicy, bias EdgeBias) !f64
pub fn sample_bytes_into(mut rng random.Rng, min_len int, max_len int, mut dst []u8) !int
pub fn sample_ascii_into(mut rng random.Rng, min_len int, max_len int, mut dst []u8) !int
pub fn sample_weighted_index(mut rng random.Rng, weights []u64) !int
```

- **Inclusive full-span bounds:** `sample_i64` covers inclusive `[low, high]`
  including `[min_i64, max_i64]` and extreme singletons (`[min_i64, min_i64]`,
  `[max_i64, max_i64]`) without overflow. Computes unsigned
  `span = u64(high) - u64(low)`; when `span == max_u64`, draws `next_u64()`
  directly; otherwise uses Lemire rejection `next_u64_bounded(span + 1)` (zero
  modulo bias). Same full-span handling for `sample_u64`.
- **Deduplicated edge branch & mixture semantics:** Under `.edge_weighted`,
  `edge_permille / 1000` is the probability of taking the **edge branch** (not
  total probability of observing an edge value, since uniform draws can also
  hit boundaries). Candidates are constructed with overflow-safe neighbor
  guards (`low+1` only if `low < high`, `high-1` only if `high > low`, plus
  in-range `0`, `1`, `-1`) and deduplicated before uniform selection.
- **`sample_f64` contract:** Requires finite `low <= high`. Rejects
  `nf == .include_specials && bias.policy == .uniform_only` with
  `err_invalid_config` (no hidden special-value probability!). Under
  `.finite_only`, handles singleton `low == high` directly; for `low < high`,
  uniform branch draws from `[low, high)` and edge branch selects from
  deduplicated in-range finite boundaries `{low, high, 0.0, 1.0, -1.0}`. Under
  `.include_specials` + `.edge_weighted`, the edge branch splits 50/50 between
  in-range finite boundaries and the 7 explicit IEEE specials
  `[-0.0, +0.0, -min_subnormal, +min_subnormal, -Inf, +Inf, qNaN]`.
- **Error atomicity:** Invalid ranges, invalid `EdgeBias`, non-finite bounds,
  undersized `dst` (`err_buffer_too_small`), empty/all-zero `weights`
  (`err_empty_domain`), or `u64`-overflowing weight sums (`err_limit_exceeded`
  `40006`) fail closed **before** advancing `rng` or writing `dst`.

### 3. Deterministic Shrinking (`Shrinker[T]`)

```v
pub enum ShrinkPolicy {
	unset
	disabled
	enabled
}

pub enum ShrinkMatchPolicy {
	unset
	any_fail
	same_failure_code
}

pub type ShrinkFn[T] = fn (current T, attempt int, user_data voidptr) ?T

pub struct Shrinker[T] {
	shrink_fn   ShrinkFn[T] = unsafe { nil }
	user_data   voidptr
	initialized bool
}

pub fn new_shrinker[T](shrink_fn ShrinkFn[T], user_data voidptr) !Shrinker[T]
pub fn (s Shrinker[T]) is_valid() bool
pub fn (s Shrinker[T]) candidate(current T, attempt int) ?T

pub fn shrink_i64_toward(current i64, target i64, attempt int) ?i64
pub fn shrink_u64_toward(current u64, target u64, attempt int) ?u64
pub fn shrink_f64_toward(current f64, target f64, attempt int) ?f64
pub fn shrink_bytes_into(current []u8, attempt int, mut out []u8) !(int, bool)
```

- **Strict well-founded progress:**
  - `shrink_i64_toward` / `shrink_u64_toward`: strictly lowers `u64` distance
    to `target`, never emits `current`, handles `min_i64` and `max_u64`
    without overflow.
  - `shrink_f64_toward`: rejects non-finite `target` (`none`), strictly lowers
    lexicographic rank `(special_rank, ulp_dist_to_target)` where `NaN` = rank
    3 -> `+-Inf` = rank 2 -> `-0.0` (when `target == +0.0`) = rank 1 -> finite
    = rank 0 (trying `target`, truncation toward `target`, and exact midpoint
    halving strictly reducing ULP distance). Never emits `current` itself.
  - `shrink_bytes_into`: returns `(candidate_len, true)` when candidate exists,
    `(0, false)` when candidates are exhausted (or `attempt < 0`), and fails
    closed with `err_buffer_too_small` (`40009`) if `out.len < candidate_len`
    (never hides buffer error as `none`).

### 4. Property Runner (`run_property`, `property`)

```v
pub enum CheckVerdict {
	unset
	pass
	fail
	discard
}

pub struct Verdict {
pub:
	status       CheckVerdict
	failure_code int
}

pub fn verdict_pass() Verdict
pub fn verdict_fail(failure_code int) Verdict
pub fn verdict_discard() Verdict

pub type PropertyFn[T] = fn (value T, user_data voidptr) Verdict

pub enum ValueLifetime {
	unset
	value_pod
	owned_drop
}

pub type DropFn[T] = fn (mut T)

pub enum PropertyStatus {
	unset
	passed
	falsified
	exhausted_discards
	generator_failed
}

pub struct PropertyConfig {
pub:
	seed                Seed
	cases               int
	max_discards        int
	min_size            int
	max_size            int
	shrink_policy       ShrinkPolicy
	shrink_match        ShrinkMatchPolicy // required != .unset when .enabled; must be .unset when .disabled
	max_shrink_steps    int
	max_shrink_attempts int
	value_lifetime      ValueLifetime
}

pub struct PropertyReport[T] {
	lifetime ValueLifetime
	drop_fn  DropFn[T] = unsafe { nil }
pub:
	status                  PropertyStatus
	passed                  bool
	root_seed               Seed
	failing_seed            Seed
	cases_run               int
	discards                int
	failing_case_index      int
	failing_case_size       int
	shrink_steps            int
	shrink_attempts         int
	shrink_budget_exhausted bool
	failure_code            int
	has_counterexample      bool
pub mut:
	counterexample T
}

pub fn (mut r PropertyReport[T]) destroy()

pub fn run_property[T](cfg PropertyConfig, gen Gen[T], prop PropertyFn[T], shrinker Shrinker[T], drop_fn DropFn[T], user_data voidptr) !PropertyReport[T]
pub fn property[T](cfg PropertyConfig, gen Gen[T], prop PropertyFn[T], shrinker Shrinker[T], drop_fn DropFn[T], user_data voidptr) !PropertyReport[T]
```

- **Fail-closed config & verdict rules:**
  - Rejects invalid `seed`, `cases <= 0`, `max_discards < 0`, `min_size < 0`,
    `max_size < min_size`, `.unset` `shrink_policy`/`value_lifetime`,
    contradictory shrink configs (`.enabled` requires `shrinker.is_valid()`,
    `shrink_match != .unset`, `max_shrink_steps > 0`,
    `max_shrink_attempts >= max_shrink_steps`; `.disabled` requires
    `shrink_match == .unset`, `max_shrink_steps == 0`,
    `max_shrink_attempts == 0`), or contradictory `drop_fn`.
  - Returning `Verdict{ status: .unset }` fails closed immediately with
    `err_invalid_verdict` (`40011`) after dropping any live owned value —
    never misreported as `.passed` or `.falsified`.
  - In `run_property`, `case_seed = cfg.seed.derive(attempt_index)` uses
    the stable attempt counter across passes and discards so replaying
    `gen.sample(report.failing_seed, report.failing_case_size)` reproduces the
    exact original input. Under `.any_fail`, `PropertyReport.failure_code`
    (and `ModelReport.failure_code` in `run_model`) records the failure code
    of the final minimized counterexample / command sequence.
  - `property` returns `PropertyReport[T]` only on `.passed`; otherwise it
    calls `rep.destroy()` and returns `err_property_failed` (`40007`) on
    `.falsified`, `err_discards_exhausted` (`40008`) on `.exhausted_discards`,
    or `err_invalid_input` (`40004`) on `.generator_failed` (destroying any
    caught generator `IError` via `errors.destroy_error(err)` first so 0 bytes
    leak under `-gc none`).
  - **Callback contract (`.owned_drop`):** `Gen` returns a freshly owned `T`,
    `prop` borrows `T`, and `Shrinker` MUST return a freshly owned non-aliasing
    `T` so dropping old `best` never invalidates `cand` and vice versa.

### 5. State-Aware Model Testing (`run_model`)

```v
pub enum ModelStepOutcome {
	unset
	accepted
	rejected
	mismatch
}

pub struct StepResult {
pub:
	outcome      ModelStepOutcome
	failure_code int
}

pub type ModelInitFn[M, S] = fn (Seed, voidptr) !(M, S)
pub type ModelGenCmdFn[M, C] = fn (mut random.Rng, &M, int, voidptr) !C
pub type ModelStepFn[M, S, C] = fn (mut M, mut S, C, voidptr) StepResult
pub type ModelDestroyFn[M, S] = fn (mut M, mut S, voidptr)

pub struct ModelConfig {
pub:
	seed                Seed
	restarts            int
	steps_per_run       int
	min_accepted_steps  u64               // required >= 1 and <= restarts * steps_per_run
	shrink_policy       ShrinkPolicy
	shrink_match        ShrinkMatchPolicy // required != .unset when .enabled; .unset when .disabled
	max_shrink_steps    int
	max_shrink_attempts int
}

pub enum ModelStatus {
	unset
	passed
	falsified
	vacuous_transitions
}

pub struct ModelReport[C] {
pub:
	status                  ModelStatus
	passed                  bool
	root_seed               Seed
	failing_seed            Seed
	restarts_run            int
	failing_run             int
	total_steps             u64
	accepted_steps          u64
	rejected_steps          u64
	original_cmd_len        int
	shrunk_cmd_len          int
	mismatch_step           int
	shrink_steps            int
	shrink_attempts         int
	shrink_budget_exhausted bool
	failure_code            int
pub mut:
	failing_commands []C
}

pub fn (mut r ModelReport[C]) destroy()

pub fn run_model[M, S, C](cfg ModelConfig, init_fn ModelInitFn[M, S], gen_fn ModelGenCmdFn[M, C], step_fn ModelStepFn[M, S, C], destroy_fn ModelDestroyFn[M, S], user_data voidptr) !ModelReport[C]
```

- Commands `C` must be POD/value types (no heap pointers).
- `cfg.min_accepted_steps` MUST be `>= 1` and `<= u64(cfg.restarts) * u64(cfg.steps_per_run)`
  (fail closed on `0` or unreachable minimum).
- `ModelStepOutcome.unset` fails closed immediately with `err_invalid_verdict`
  (`40011`) after invoking `destroy_fn`.
- `ModelStepOutcome.rejected` MUST leave `(M, S)` unchanged.
- On `.mismatch`, truncates at `mismatch_step + 1`; under `.enabled` shrinking,
  re-runs each delta-debugging candidate from a fresh `init_fn(failing_seed)`
  (and calls `destroy_fn` on every trial), preserving `ShrinkMatchPolicy`
  (exact `failure_code` under `.same_failure_code`) and updating `mismatch_step`
  to the replayed mismatch index of the minimized sequence.
- If no mismatch occurs across all restarts but `accepted_steps <
  cfg.min_accepted_steps`, returns `ModelStatus.vacuous_transitions`
  (`passed == false`).

### 6. Exhaustive Small-Alphabet, Pair & Chunk-Split Verification (`exhaustive.v`)

Deterministic zero-allocation-per-iteration enumerators for differential testing
against independent oracles over small POD alphabets and streaming chunk cut
boundaries:

```v
pub enum ExhaustiveBudgetPolicy {
	unset
	require_complete
	stop_at_budget
}

pub enum PairOrder {
	unset
	by_total_len
	by_first_then_second
}

pub enum ChunkSplitPolicy {
	unset
	non_empty_chunks
	allow_empty_chunks
}

pub enum ExhaustiveStatus {
	unset
	passed
	falsified
	budget_exhausted
	all_discarded
}

pub type ExhaustiveSeqFn[T] = fn (seq []T, user_data voidptr) Verdict
pub type ExhaustivePairFn[T] = fn (a []T, b []T, user_data voidptr) Verdict
pub type ExhaustiveChunkSplitFn[T] = fn (input []T, cuts []int, user_data voidptr) Verdict

pub struct PairLengths {
pub:
	len_a int
	len_b int
}

pub struct ExhaustiveSeqConfig {
pub:
	min_len       int
	max_len       int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
}

pub struct ExhaustivePairConfig {
pub:
	min_len_a     int
	max_len_a     int
	min_len_b     int
	max_len_b     int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
	order         PairOrder
}

pub struct ExhaustiveChunkSplitConfig {
pub:
	min_cuts      int
	max_cuts      int
	max_cases     u64
	budget_policy ExhaustiveBudgetPolicy
	split_policy  ChunkSplitPolicy
}

pub fn (c ExhaustiveSeqConfig) validate() !
pub fn (c ExhaustivePairConfig) validate() !
pub fn (c ExhaustiveChunkSplitConfig) validate() !

pub fn count_exhaustive_seqs(alphabet_len int, min_len int, max_len int) !u64
pub fn count_exhaustive_pairs(alphabet_len int, min_len_a int, max_len_a int, min_len_b int, max_len_b int) !u64
pub fn count_exhaustive_chunk_splits(input_len int, min_cuts int, max_cuts int, split_policy ChunkSplitPolicy) !u64

pub fn run_exhaustive_seq[T](cfg ExhaustiveSeqConfig, alphabet []T, prop ExhaustiveSeqFn[T], user_data voidptr) !ExhaustiveSeqReport[T]
pub fn run_exhaustive_pairs[T](cfg ExhaustivePairConfig, alphabet []T, prop ExhaustivePairFn[T], user_data voidptr) !ExhaustivePairReport[T]
pub fn run_exhaustive_chunk_splits[T](cfg ExhaustiveChunkSplitConfig, input []T, prop ExhaustiveChunkSplitFn[T], user_data voidptr) !ExhaustiveChunkSplitReport

pub fn decode_exhaustive_seq_into[T](cfg ExhaustiveSeqConfig, alphabet []T, case_index u64, mut out []T) !int
pub fn decode_exhaustive_pair_into[T](cfg ExhaustivePairConfig, alphabet []T, case_index u64, mut out_a []T, mut out_b []T) !PairLengths
pub fn decode_exhaustive_chunk_split_into(cfg ExhaustiveChunkSplitConfig, input_len int, case_index u64, mut out_cuts []int) !int
```

- **Fail-closed validation & overflow safety:** Zero-value configs, `.unset`
  policies, `max_cases == 0`, nil callbacks, inverted length/cut ranges
  (`err_invalid_range`), empty alphabets (`err_empty_domain`), duplicate or
  non-reflexive (`NaN`) alphabet symbols (`err_invalid_input`), lengths above
  `max_exhaustive_seq_len` (`65536`) or cuts above `max_exhaustive_cuts`
  (`4096`), and `u64` power/product/binomial overflows (`err_limit_exceeded`)
  fail closed before running any case. Under `.require_complete`, domains
  exceeding `max_cases` fail closed with `err_limit_exceeded` before invoking
  the callback; under `.stop_at_budget`, working scratch is bounded to the
  prefix reachable within `max_cases` and reaching `max_cases` returns
  `ExhaustiveStatus.budget_exhausted` (`passed == false`).
- **Zero-allocation hot path & deterministic first counterexample:** Working
  symbol/digit/cut buffers are allocated once up front and reused in place via
  an `O(1)`-amortized lexicographic odometer. The first `.fail` verdict is
  automatically the shortest lexicographically minimal counterexample for
  `run_exhaustive_seq`, the shortest combined-length (`len(a) + len(b)`)
  counterexample for `run_exhaustive_pairs` under `.by_total_len` (or earliest
  `(a, b)` in product order under `.by_first_then_second`), and the fewest-cut
  lexicographically minimal split for `run_exhaustive_chunk_splits`. Symbols
  `T` must be POD value types; only on failure is the counterexample shallow-
  copied into the report, and `destroy()` frees it idempotently and zeroes the
  report.
- **Anti-vacuousness & direct replay:** Returning `Verdict{ status: .unset }`
  fails closed with `err_invalid_verdict` (`40011`). If every visited case in a
  complete domain returns `.discard`, the runner returns
  `ExhaustiveStatus.all_discarded` (`passed == false`). Any valid domain
  `case_index < total_cases` (including under `.stop_at_budget`) can be
  reconstructed directly without heap allocation via `decode_exhaustive_*_into`
  — error-atomic on undersized or overlapping destination buffers, with
  `O(|A|^2 + L)` cost for sequence/pair decoding (re-validating alphabet
  uniqueness) and `O(k * log N)` binomial binary search (`O(1)` final slot) for
  chunk-split decoding.
- **Word-boundary pairing guidance:** Exhaustive small-alphabet tests over short
  lengths (e.g., `len <= 8`) cannot by themselves reach 64-bit or 128-bit word
  boundaries (`63/64/65`, `127/128/129`). Always pair short exhaustive runs with
  targeted boundary-length suites and chunk-split tests spanning those offsets.

### 7. Bounded Zeller Delta Debugging (`ddmin.v`)

Deterministic stateful delta debugging (`ddmin`) over raw byte slices or
ascending index subsets with explicit evaluation/step budgets, exact
1-minimality certification, and optional exact content-verified deduplication:

```v
pub enum DdminDedupPolicy {
	unset
	disabled
	exact_bounded
}

pub enum DdminStatus {
	unset
	minimized_one_minimal
	budget_exhausted
}

pub struct DdminConfig {
pub:
	max_evals         int
	max_steps         int
	match_policy      ShrinkMatchPolicy
	dedup_policy      DdminDedupPolicy
	max_cache_entries int
	max_cache_bytes   int
}

pub fn (c DdminConfig) validate() !

pub type DdminBytesFn = fn (cand []u8, user_data voidptr) Verdict
pub type DdminIndicesFn = fn (indices []int, user_data voidptr) Verdict

pub struct DdminBytesReport {
pub:
	status           DdminStatus
	is_one_minimal   bool
	budget_exhausted bool
	original_len     int
	minimized_len    int
	evals_run        int
	cache_hits       int
	steps_succeeded  int
	failure_code     int
pub mut:
	witness []u8
}

pub fn (mut r DdminBytesReport) destroy()

pub struct DdminIndicesReport {
pub:
	status           DdminStatus
	is_one_minimal   bool
	budget_exhausted bool
	original_len     int
	minimized_len    int
	evals_run        int
	cache_hits       int
	steps_succeeded  int
	failure_code     int
pub mut:
	witness []int
}

pub fn (mut r DdminIndicesReport) destroy()

pub fn ddmin_bytes(input []u8, cfg DdminConfig, pred_fn DdminBytesFn, user_data voidptr) !DdminBytesReport
pub fn ddmin_indices(item_count int, cfg DdminConfig, pred_fn DdminIndicesFn, user_data voidptr) !DdminIndicesReport
```

- **Fail-closed validation & budget accounting:** Rejects `.unset` policies,
  non-positive `max_evals`/`max_steps`, non-zero cache limits when `.disabled`,
  non-positive or out-of-range cache limits when `.exact_bounded`, nil
  `pred_fn`, negative `item_count`, inputs exceeding `max_ddmin_input_len`,
  non-failing baselines (`err_invalid_input`), and `.unset` verdicts anywhere
  during shrinking (`err_invalid_verdict`). The baseline evaluation counts
  toward `cfg.max_evals` so total callback invocations never exceed `max_evals`.
- **Exact 1-minimality & exact content cache:** Uses complement-first Zeller
  partitioning with circular resume (`u64` overflow-safe split offsets) plus
  subset-on-stall (`n >= 3`) for non-monotonic interference predicates. Under
  `DdminDedupPolicy.exact_bounded`, the open-addressing hash table is eagerly
  pre-allocated to the next power of two `>= 2 * max_cache_entries` (choose
  `max_cache_entries` proportional to `max_evals`), and cache hits verify exact
  byte/index equality on hash match (never hash-only, zero collision
  unsoundness). Callbacks MUST be pure, deterministic, and extensional (verdict
  depends solely on element contents and immutable `user_data`, never on slice
  pointer, capacity, or ownership flags). When `status == .minimized_one_minimal`
  (`is_one_minimal == true`), `witness` reproduces the failure under
  `cfg.match_policy` AND every single-element deletion of `witness` was verified
  not to reproduce it. When `max_evals` or `max_steps` is hit first, reports
  `.budget_exhausted` (`is_one_minimal == false`) with the smallest failing
  witness found so far.

## Epistemic Limits

Property testing, model-based testing, delta debugging, and bounded exhaustive
small-alphabet verification falsify and minimize bugs within explicit sample,
shrink, evaluation, alphabet, length, and cut budgets; passing all enumerated
cases over a small alphabet or bounded length does not prove universal
correctness over arbitrary alphabets or larger inputs, and 1-minimality is
certified only when `status == .minimized_one_minimal` for a pure deterministic
predicate (1-minimality guarantees no single-element deletion reproduces the
failure, not global shortest-subset optimality for arbitrary non-monotonic
predicates).
inputs (such as word boundaries `63/64/65` and `127/128/129`) or replace DRIFT
contracts or formal verification.
