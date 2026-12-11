# Module `check.concurrent` (`import check.concurrent`)

**Priority:** P1 · **Layer:** 1 · **Error codes:** `40300..40399`

Self-contained bounded concurrency verification (zero dependency on deferred
`simulation`):
1. Thread-safe interval `History[I, O]` with generational `OpHandle` and exact
   iterative Wing-Gong-Lowe (WGL) bounded linearizability oracle
   (`check_linearizability`).
2. Cooperative deterministic schedule runner (`round_robin`, `random_seeded`,
   Burckhardt et al. `pct_bug_depth`) with runner-owned `base.clock.ManualClock`,
   self-contained `Schedule` replay, and bounded exploration.
3. Real OS-thread contention stress harness (`run_stress`) built on root
   `tasks.TaskGroup` with a controller-owned open/abort start gate.

Note: V 0.5.3 requires single-character generic parameter names (`S`, `I`, `O`).

## Imports

`check`, `base.errors`, `base.clock`, `base.context`, `memory`,
`kernels.random`, `tasks` (root module only), `sync`, `sync.stdatomic`, `time`.

## Constants & Error Codes (`40300..40399`)

```v
pub const max_linearizability_ops = 64

pub const err_invalid_config = 40301        // .invalid_input
pub const err_uninitialized = 40302         // .invalid_input
pub const err_invalid_operation = 40303     // .invalid_input
pub const err_history_full = 40304          // .limit_exceeded
pub const err_invalid_interval = 40305      // .invalid_input
pub const err_limit_exceeded = 40306        // .limit_exceeded
pub const err_invalid_actor = 40307         // .invalid_input
pub const err_invalid_spec = 40308          // .invalid_input
pub const err_incomplete_operation = 40309  // .invalid_input
pub const err_replay_divergence = 40310     // .conflict
pub const err_stress_failed = 40311         // .conflict
```

## Public API

### 1. Interval `History[I, O]` & Bounded Linearizability Checker

```v
pub enum TimestampMode {
	unset
	sequence_counter
	clock_ns
}

pub enum BoundaryOrder {
	unset
	strict_before_only // a precedes b iff a.completed && a.return_ts < b.invoke_ts
	non_strict_before  // a precedes b iff a.completed && a.return_ts <= b.invoke_ts (a.id != b.id)
}

pub enum PendingPolicy {
	unset
	reject_incomplete       // any op with completed == false fails closed (err_incomplete_operation)
	allow_omit_or_linearize // Herlihy-Wing: incomplete ops may be omitted or linearized once
}

pub enum MemoPolicy {
	unset
	disabled
	exact_hash_and_eq // memoizes (visited_mask, state_hash, state) verified by exact StateEqFn
}

pub struct HistoryConfig {
pub:
	max_ops        int
	clock          bctx.MonotonicClockRef
	timestamp_mode TimestampMode
}

pub struct OpHandle {
	owner_id u64
	gen      u64
	id       int
	valid    bool
}

pub fn (h OpHandle) is_valid() bool
pub fn (h OpHandle) op_id() int

pub struct Operation[I, O] {
pub:
	id        int
	actor_id  int
	invoke_ts u64
	return_ts u64
	completed bool
	input     I
	output    O
}

pub struct History[I, O] {
mut:
	state &HistoryState[I, O] = unsafe { nil }
}

pub fn new_history[I, O](cfg HistoryConfig) !History[I, O]
pub fn (mut h History[I, O]) record_invoke(actor_id int, input I) !OpHandle
pub fn (mut h History[I, O]) record_return(handle OpHandle, output O) !
pub fn (mut h History[I, O]) add_operation(op Operation[I, O]) !
pub fn (h &History[I, O]) is_valid() bool
pub fn (h &History[I, O]) len() int
pub fn (h &History[I, O]) cap() int
pub fn (h &History[I, O]) at(index int) !Operation[I, O]
pub fn (mut h History[I, O]) reset()
pub fn (mut h History[I, O]) destroy()

pub type InitStateFn[S] = fn (voidptr) S
pub type StepFn[S, I, O] = fn (S, I, voidptr) (S, O, bool)
pub type OutputEqFn[O] = fn (O, O, voidptr) bool
pub type StateHashFn[S] = fn (S, voidptr) u64
pub type StateEqFn[S] = fn (S, S, voidptr) bool

pub struct Model[S, I, O] {
pub:
	init_fn    InitStateFn[S] = unsafe { nil }
	step_fn    StepFn[S, I, O] = unsafe { nil }
	output_eq  OutputEqFn[O] = unsafe { nil }
	state_hash StateHashFn[S] = unsafe { nil }
	state_eq   StateEqFn[S] = unsafe { nil }
	user_data  voidptr
}

pub struct CheckConfig {
pub:
	max_search_steps u64
	boundary_order   BoundaryOrder
	pending_policy   PendingPolicy
	memo_policy      MemoPolicy
	max_memo_entries int
}

pub enum LinearizabilityStatus {
	unset
	linearizable
	non_linearizable
	budget_exhausted
}

pub struct Counterexample {
pub mut:
	deepest_valid_prefix []int
	blocking_op_ids      []int
pub:
	max_prefix_len int
	history_len    int
}

pub fn (mut c Counterexample) destroy()

pub struct LinearizabilityReport {
pub:
	status         LinearizabilityStatus
	linearizable   bool
	steps_explored u64
	memo_hits      u64
pub mut:
	linearization_order []int
	counterexample      Counterexample
}

pub fn (mut r LinearizabilityReport) destroy()

pub fn check_linearizability[S, I, O](history &History[I, O], model Model[S, I, O], cfg CheckConfig) !LinearizabilityReport
```

- **Pure value/POD invariant (`S`, `I`, `O`):** `S`, `I`, and `O` MUST be
  pure value/POD types without shared heap pointers or mutable slices (use
  fixed-size inline arrays such as `[16]int` for bounded queue/map models).
  `step_fn` MUST be pure and deterministic, and `state_eq` MUST check full
  observational future-behavior equivalence. This guarantees zero cross-branch
  mutation during DFS/memoization and zero leaks under `-gc none`.
- **Generational `OpHandle`:** `record_invoke` validates `actor_id >= 0`
  (`err_invalid_actor` `40307`) and returns an `OpHandle` bound to `owner_id`
  and `generation`. `record_return` rejects stale (post-`reset()`), foreign,
  uninitialized, or already-completed handles with `err_invalid_operation`
  (`40303`).
- **Atomic snapshot & exact WGL DFS:** `check_linearizability` validates
  `model` (`err_invalid_spec` `40308` if `init_fn`/`step_fn`/`output_eq` nil,
  or `state_hash`/`state_eq` nil under `.exact_hash_and_eq`), snapshots the
  history under lock into local storage, releases the lock before invoking any
  model callback, rejects `n > max_linearizability_ops` (`err_limit_exceeded`
  `40306`), excludes self-edges (`i != j`), and compares `output_eq` ONLY for
  completed operations. When the memo table reaches `max_memo_entries`, new
  memo insertions stop cleanly without falsely pruning unexplored branches.
  Note: under `.non_strict_before`, two distinct completed zero-duration
  operations sharing `[t, t]` mutually precede each other and yield
  `.non_linearizable`; `.sequence_counter` assigns unique strictly increasing
  timestamps preventing zero-duration ties.
- **Budget honesty:** Exhausting `cfg.max_search_steps` returns
  `LinearizabilityStatus.budget_exhausted` (`linearizable == false`) — never
  misclassified as `.linearizable` or `.non_linearizable`.

### 2. Controlled Deterministic `Schedule` Runner (Runner-Owned `ManualClock`)

```v
pub enum SchedulePolicy {
	unset
	round_robin
	random_seeded
	pct_bug_depth
}

pub enum ActorStepStatus {
	unset
	yielded
	blocked
	completed
	failed
}

pub struct ActorStepResult {
pub:
	status     ActorStepStatus
	advance_ns u64
	error_code int
}

// Read-only clock pointer: the runner has sole write authority via ActorStepResult.advance_ns.
pub type ActorStepFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) ActorStepResult
pub type InvariantFn = fn (step int, clk &clock.ManualClock, user_data voidptr) bool
pub type ResetStateFn = fn (seed check.Seed, user_data voidptr) !

pub struct ScheduleConfig {
pub:
	seed            check.Seed
	policy          SchedulePolicy
	actor_count     int
	max_steps       int
	bug_depth       int // required >= 1 and (bug_depth - 1) <= max_steps for pct_bug_depth; 0 otherwise
	initial_wall    clock.Timestamp
	initial_mono_ns u64
}

pub struct ScheduleChoice {
pub:
	step       int
	actor_id   int
	outcome    ActorStepStatus
	advance_ns u64
	virtual_ns u64
}

pub struct Schedule {
pub:
	seed            check.Seed
	policy          SchedulePolicy
	actor_count     int
	max_steps       int
	bug_depth       int
	initial_wall    clock.Timestamp
	initial_mono_ns u64
	terminal_status ScheduleStatus
	failed_actor    int
	failure_code    int
pub mut:
	choices []ScheduleChoice
}

pub fn (mut s Schedule) destroy()

pub enum ScheduleStatus {
	unset
	completed
	invariant_violated
	actor_failed
	deadlocked
	step_budget_exhausted
}

pub struct ScheduleReport {
pub:
	status           ScheduleStatus
	passed           bool
	seed             check.Seed
	steps_run        int
	actors_completed int
	failed_actor     int
	failure_code     int
	final_mono_ns    u64
pub mut:
	schedule Schedule
}

pub fn (mut r ScheduleReport) destroy()

pub enum ExplorationStatus {
	unset
	completed_all
	found_violation
	inconclusive_budget
}

pub struct ExplorationReport {
pub:
	status            ExplorationStatus
	schedules_run     int
	budget_exhausted  int
	passed            bool
	failing_index     int
	failing_seed      check.Seed
pub mut:
	failing_report ScheduleReport
}

pub fn (mut r ExplorationReport) destroy()

pub fn run_schedule(cfg ScheduleConfig, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ScheduleReport
pub fn replay_schedule(schedule &Schedule, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ScheduleReport
pub fn explore_schedules(cfg ScheduleConfig, num_schedules int, reset_fn ResetStateFn, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ExplorationReport
```

- **Sole clock-write authority & overflow checks:** `ActorStepFn` receives
  read-only `&clock.ManualClock`. The runner validates `advance_ns <=
  u64(max_i64)` and propagates any `ManualClock.advance` overflow as
  `err_invalid_operation` (`40303`).
- **Blocked polls & deadlock detection:** `.blocked` callbacks MUST be
  side-effect-free (`advance_ns` must be `0`, else `err_invalid_operation`).
  On each step, the runner probes actors in policy order until one returns
  `.yielded`, `.completed`, or `.failed`; if every remaining incomplete actor
  returns `.blocked`, the runner terminates with `ScheduleStatus.deadlocked`.
  Returning `.unset` fails closed with `err_invalid_operation`.
- **PCT (`pct_bug_depth`) validation:** Requires `bug_depth >= 1` and
  `bug_depth - 1 <= max_steps` (and `bug_depth == 0` when `policy !=
  .pct_bug_depth`). Picks `k = bug_depth - 1` distinct priority-change points
  via `kernels.random.Rng.sample_indices_into` (O(k), guaranteed termination)
  and demotes the runnable actor selected at each change point (never a blocked
  actor). Set `max_steps` to approximate the expected execution length for tight
  PCT change-point placement.
- **Self-contained `replay_schedule`:** Replays directly from `schedule`
  (carrying `initial_wall`, `initial_mono_ns`, `actor_count`, `max_steps`,
  persisted terminal verdict `terminal_status`/`failed_actor`/`failure_code`,
  and recorded `choices`). Unset `terminal_status` fails with
  `err_invalid_config` (`40301`); any outcome/advance/verdict divergence or
  truncated non-terminal schedule fails closed with `err_replay_divergence`
  (`40310`).

### 3. Real Multi-Threaded Stress Harness (`run_stress`)

```v
pub type StressOpFn[I, O] = fn (mut ctx bctx.Context, worker_id int, op_index int, mut rng random.Rng, mut hist History[I, O], user_data voidptr) !

pub struct StressConfig {
pub:
	seed           check.Seed
	worker_count   int
	ops_per_worker int
	max_callbacks  int
	max_children   int
}

pub fn run_stress[I, O](mut parent_ctx bctx.Context, cfg StressConfig, op_fn StressOpFn[I, O], user_data voidptr) !History[I, O]
```

- Uses a controller-owned **open/abort start gate** together with root
  `tasks.new_group` (`max_concurrency: cfg.worker_count`, `error_policy:
  .fail_fast`).
- Any partial `spawn` failure, `parent_ctx` cancellation, or worker error
  aborts and wakes every parked worker **before** `TaskGroup.wait` /
  `TaskGroup.destroy` unconditionally joins all threads, destroys the partial
  `History[I, O]`, and returns the failure (`err_stress_failed` `40311` or
  context cancellation). Zero deadlocks, zero orphan threads, zero leaks.

## Epistemic Limits

- Bounded WGL linearizability verifies only the recorded `History` (up to
  `max_linearizability_ops` operations and `max_search_steps`); passing does
  not prove linearizability for all executions or weak memory models (ARM/x86
  store-buffer reorderings require real multi-core stress and TSan runs).
- Controlled cooperative scheduling does not substitute for real multi-threaded
  execution under `run_stress` and `make tsan`.
- Fairness and general liveness cannot be proved by bounded step budgets.
