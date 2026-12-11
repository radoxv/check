# Module `check.fault` (`import check.fault`)

**Priority:** P2 · **Layer:** 1 · **Error codes:** `40200..40299`

Simulation-independent named-point fault injection (`FaultPlan`,
`FaultInjector`, owner-bound `PointId`, explicit `TriggerCap`, `Failure`,
`FaultReport`) for test-only I/O, allocator, network, and storage adapters with
exact seeded replay and monotonic virtual-clock trace recording
(`base.context.MonotonicClockRef`, compatible with `base.clock.ManualClock`).

## Imports

`check`, `base.errors`, `base.context`, `memory`, `kernels.random`, `sync`,
`sync.stdatomic`.

## Constants & Error Codes (`40200..40299`)

```v
pub const max_point_name_len = 64

pub const err_invalid_config = 40201        // .invalid_input
pub const err_uninitialized = 40202         // .invalid_input
pub const err_invalid_point = 40203         // .invalid_input
pub const err_invalid_rule = 40204          // .invalid_input
pub const err_point_limit_exceeded = 40205  // .limit_exceeded
pub const err_rule_limit_exceeded = 40206   // .limit_exceeded
pub const err_unknown_point = 40207         // .not_found
pub const err_buffer_too_small = 40208      // .invalid_input
pub const err_invalid_failure = 40209       // .invalid_input
```

## Public API

### 1. Inline Point Names, Owner-Bound `PointId`, `TriggerCap`, and `Failure`

```v
pub struct PointName {
	buf [64]u8
	n   u8
}

pub fn new_point_name(name string) !PointName
pub fn (p PointName) is_valid() bool
pub fn (p PointName) len() int
pub fn (p PointName) equals_str(s string) bool
pub fn (p PointName) copy_into(mut dst []u8) !int

pub struct PointId {
	owner_id u64
	idx      u32
	valid    bool
}

pub fn (id PointId) is_valid() bool
pub fn (id PointId) index() int

pub enum TriggerCapKind {
	unset
	finite
	unlimited
}

pub struct TriggerCap {
	k   TriggerCapKind
	max u64
}

pub fn cap_times(max_triggers u64) !TriggerCap // requires max_triggers >= 1
pub fn cap_unlimited() TriggerCap
pub fn (c TriggerCap) validate() !

pub enum FailureKind {
	unset
	error_code
	timeout
	partial_io
	corrupt_bytes
	delay_ns
	oom
}

pub struct Failure {
pub:
	kind          FailureKind
	error_code    int
	category      errors.Code
	partial_bytes int
	delay_ns      u64
	corrupt_xor   u8
}

pub fn fail_error(error_code int, category errors.Code) !Failure
pub fn fail_timeout(error_code int) !Failure
pub fn fail_partial_io(partial_bytes int) !Failure
pub fn fail_corrupt(corrupt_xor u8) !Failure
pub fn fail_delay(delay_ns u64) !Failure
pub fn fail_oom(error_code int) !Failure
pub fn (f Failure) validate() !
pub fn (f Failure) is_error_kind() bool
pub fn (f Failure) raise() !
```

- **Point name grammar:** 1..64 ASCII bytes matching `[a-zA-Z0-9._:-]`. Stored
  inline in `[64]u8` so point registration, checks, and traces allocate 0 heap
  strings.
- **Owner-bound `PointId`:** carries unique atomic `owner_id` of its owning
  `FaultPlan` or `FaultInjector`. Passing a foreign or uninitialized `PointId`
  to `check_id` fails closed with `err_invalid_point` (`40203`).
- **No magic `0 == unlimited`:** `TriggerCap` has `.unset` zero value (fails
  closed with `err_invalid_rule`), explicit `cap_times(n)!` (`n >= 1`), and
  explicit `cap_unlimited()`.
- **No hidden sleeps:** `FailureKind.delay_ns` reports an explicit virtual
  delay `delay_ns > 0`; `check.fault` never calls `time.sleep`. Test adapters
  advance `base.clock.ManualClock` deterministically.
- **`raise() !`:** ALWAYS fails: for `.error_code`, `.timeout`, and `.oom`
  (where `is_error_kind() == true`), returns `errors.new_literal(f.error_code,
  f.category, ...)`; for `.partial_io`, `.corrupt_bytes`, `.delay_ns`, or
  invalid `Failure{}`, fails closed with `err_invalid_failure` (`40209`).
  `fail_error`/`fail_timeout`/`fail_oom` also reject `error_code == err_invalid_failure`
  so callers can always distinguish injected errors from misuse.

### 2. `FaultPlan`, Heap-Backed `FaultInjector`, and Traces

```v
pub enum TriggerKind {
	unset
	always
	once_next
	after_n_hits
	every_n_hits
	probabilistic
}

pub enum UnknownPointPolicy {
	unset
	pass_through
	reject_unknown
}

pub struct PlanConfig {
pub:
	seed                 check.Seed
	max_points           int
	max_rules            int
	max_trace            int
	unknown_point_policy UnknownPointPolicy
	clock                bctx.MonotonicClockRef
}

pub struct TraceEntry {
pub:
	seq          u64
	timestamp_ns u64
	point        PointName
	hit_index    u64
	injected     bool
	rule_index   int
	failure      Failure
}

pub struct FaultReport {
pub:
	seed           check.Seed
	total_checks   u64
	total_injected u64
	unknown_hits   u64
	trace_recorded int
	trace_dropped  u64
	point_count    int
	rule_count     int
}

pub struct FaultPlan { ... }

pub fn new_plan(cfg PlanConfig) !FaultPlan
pub fn (mut p FaultPlan) register_point(name string) !PointId
pub fn (mut p FaultPlan) fail_next(point string, failure Failure) !
pub fn (mut p FaultPlan) fail_after(point string, skip_hits u64, trigger_count u64, failure Failure) !
pub fn (mut p FaultPlan) fail_every(point string, period u64, offset u64, cap TriggerCap, failure Failure) !
pub fn (mut p FaultPlan) fail_probabilistic(point string, prob_permille u16, cap TriggerCap, failure Failure) !
pub fn (mut p FaultPlan) fail_always(point string, cap TriggerCap, failure Failure) !
pub fn (mut p FaultPlan) destroy()

pub struct FaultInjector {
mut:
	state &InjectorState = unsafe { nil }
}

pub fn new_injector(plan &FaultPlan) !FaultInjector
pub fn seeded(cfg PlanConfig) !FaultInjector
pub fn (mut fi FaultInjector) register_point(name string) !PointId
pub fn (fi &FaultInjector) point_id(name string) !PointId
pub fn (mut fi FaultInjector) fail_next(point string, failure Failure) !
pub fn (mut fi FaultInjector) fail_after(point string, skip_hits u64, trigger_count u64, failure Failure) !
pub fn (mut fi FaultInjector) fail_every(point string, period u64, offset u64, cap TriggerCap, failure Failure) !
pub fn (mut fi FaultInjector) fail_probabilistic(point string, prob_permille u16, cap TriggerCap, failure Failure) !
pub fn (mut fi FaultInjector) fail_always(point string, cap TriggerCap, failure Failure) !
pub fn (mut fi FaultInjector) clear_rules(point string) !
pub fn (mut fi FaultInjector) check(point string) !(Failure, bool)
pub fn (mut fi FaultInjector) check_id(id PointId) !(Failure, bool)
pub fn (mut fi FaultInjector) reset() !
pub fn (fi &FaultInjector) report() !FaultReport
pub fn (fi &FaultInjector) copy_trace_into(mut dst []TraceEntry) !int
pub fn (mut fi FaultInjector) destroy()
```

- **Deep-copy isolation:** `new_injector(&plan)` deep-copies all points, rules,
  and configuration from `plan` into a freshly allocated heap `InjectorState`
  with its own unique `owner_id`. Mutating or destroying `plan` afterward never
  affects existing injectors.
- **Auto-registration vs unknown-point check:**
  - `fail_next`, `fail_after`, `fail_every`, `fail_probabilistic`, and
    `fail_always` auto-register `point` if absent (atomically rolling back if
    `max_points` or `max_rules` would be exceeded).
  - `check(point)` on an unregistered point does **not** auto-register it:
    under `.pass_through`, it commits a non-injected trace entry and increments
    `total_checks` + `unknown_hits`; under `.reject_unknown`, it fails closed
    with `err_unknown_point` (`40207`) without mutating counters, RNG, or trace.
- **Rule evaluation & replay:** Rules attached to a point are evaluated in
  registration order; the first matching non-exhausted rule triggers. All
  operations linearize under `InjectorState.mtx` (TSan-clean). Single-threaded
  `reset()` replays decisions identically from `seed`; exact timestamp replay
  additionally requires replaying the external `ManualClock` schedule (since
  `reset()` cannot rewind a borrowed clock).
- **Rule retention & slot reclamation:** Fired or exhausted rules remain
  registered (counting toward `max_rules`) so `reset()` can deterministically
  replay the full schedule. Call `clear_rules(point)` to remove all rules for
  `point` and reclaim their rule slots.
- **Borrowed clock lifetime:** When `PlanConfig.clock` comes from
  `base.clock.ManualClock.monotonic_source()`, the `ManualClock` MUST outlive
  the `FaultPlan` and every `FaultInjector` derived from it.

## Epistemic Limits

Fault injection validates that recovery, rollback, and retry paths handle
explicitly modeled failure modes at instrumented adapter points; it does not
discover uninstrumented failure modes or certify fault tolerance.
