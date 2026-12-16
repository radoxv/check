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
pub const max_dpor_actors = 64
pub const max_dpor_step_accesses = 8
pub const max_dpor_steps = 1024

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

### 4. Stateful Source-DPOR + Sleep Sets Exploration (`concurrent/dpor.v`)

Iterative Dynamic Partial Order Reduction with a pre-allocated DFS workspace
(Flanagan-Godefroid POPL 2005 + Abdulla et al. Source-DPOR POPL 2014 +
sleep-snapshot race detection) over explicit shared-resource and blocking
dependency declarations (zero per-step workspace allocations; prefix replay
resets the runner-owned `ManualClock`):

```v
pub enum AccessKind {
	unset
	read
	write
	opaque
}

pub struct ResourceAccess {
pub:
	resource_id u64
	kind        AccessKind
}

pub enum StepEffect {
	unset
	local_pure
	resource_list
	opaque_global
}

pub enum DporAvailability {
	unset
	enabled
	blocked
}

pub struct DporProbeResult {
pub:
	availability DporAvailability
	block_effect StepEffect
	access_count int
	accesses     [max_dpor_step_accesses]ResourceAccess
}

pub struct DporStepResult {
pub:
	status       ActorStepStatus
	advance_ns   u64
	error_code   int
	effect       StepEffect
	access_count int
	accesses     [max_dpor_step_accesses]ResourceAccess
}

pub enum DporReductionPolicy {
	unset
	exhaustive_none
	dpor_sleep_sets
}

pub enum DporStopPolicy {
	unset
	stop_on_first_violation
	explore_all
}

pub enum DporStatus {
	unset
	completed_all
	found_violation
	inconclusive_budget
}

pub type DporProbeFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) DporProbeResult
pub type DporStepFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) DporStepResult
pub type DporTerminalFn = fn (status ScheduleStatus, steps_run int, clk &clock.ManualClock, user_data voidptr)

pub struct DporConfig {
pub:
	seed            check.Seed
	actor_count     int
	max_steps       int
	max_schedules   int
	reduction       DporReductionPolicy
	stop_policy     DporStopPolicy
	initial_wall    clock.Timestamp
	initial_mono_ns u64
}

pub struct DporTrace {
pub:
	seed            check.Seed
	actor_count     int
	max_steps       int
	initial_wall    clock.Timestamp
	initial_mono_ns u64
	terminal_status ScheduleStatus
	failed_actor    int
	failure_code    int
	final_mono_ns   u64
pub mut:
	choices []ScheduleChoice
}

pub fn (mut t DporTrace) destroy()

pub struct DporReplayResult {
pub:
	status           ScheduleStatus
	passed           bool
	steps_run        int
	actors_completed int
	failed_actor     int
	failure_code     int
	final_mono_ns    u64
}

pub struct DporReport {
pub:
	status                DporStatus
	passed                bool
	budget_exhausted      bool
	schedules_run         int
	steps_executed        u64
	sleep_pruned          u64
	deadlocks_found       int
	violations_found      int
	step_budget_exhausted int
	has_failing_trace     bool
pub mut:
	failing_trace DporTrace
}

pub fn (mut r DporReport) destroy()

pub fn (c DporConfig) validate() !

pub fn dpor_enabled() DporProbeResult
pub fn dpor_blocked_opaque() DporProbeResult
pub fn dpor_blocked_access(resource_id u64, kind AccessKind) DporProbeResult
pub fn dpor_always_enabled(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporProbeResult
pub fn dpor_step_local(status ActorStepStatus, advance_ns u64, error_code int) DporStepResult
pub fn dpor_step_opaque(status ActorStepStatus, advance_ns u64, error_code int) DporStepResult
pub fn dpor_step_access(status ActorStepStatus, resource_id u64, kind AccessKind) DporStepResult
pub fn dpor_step_access2(status ActorStepStatus, a ResourceAccess, b ResourceAccess) DporStepResult

pub fn explore_dpor(cfg DporConfig, reset_fn ResetStateFn, probe_fn DporProbeFn, step_fn DporStepFn, inv_fn InvariantFn, terminal_fn DporTerminalFn, user_data voidptr) !DporReport
pub fn replay_dpor_trace(trace &DporTrace, reset_fn ResetStateFn, probe_fn DporProbeFn, step_fn DporStepFn, inv_fn InvariantFn, user_data voidptr) !DporReplayResult
```

- **Fail-closed dependency declarations & guard-read contract:** Zero-value
  `.unset` availability, `StepEffect`, or `AccessKind`, blocked `.local_pure`
  probes, out-of-range `access_count`, or invalid configs fail closed
  immediately (`err_invalid_config` / `err_invalid_operation`). Unknown or
  unmodeled side effects (`.opaque_global`, `AccessKind.opaque` checked even
  against `.local_pure`), virtual clock writes (`advance_ns > 0`), terminal
  failing/invariant-violating steps, and enabling/disabling edges are
  conservatively treated as conflicting with every other actor's steps. Whenever
  `probe_fn` guards an actor's enabledness on a shared resource `g`, BOTH the
  `.blocked` probe and the `.enabled` executed step MUST include `(g, .read)`
  (or `.write` / `.opaque_global`) in their declared accesses.
- **Prefix replay, divergence detection & single-owner `DporTrace`:**
  Backtracking resets model state via `reset_fn(cfg.seed, user_data)`, replays
  `trace[0..depth-1]` verifying availability, step outcome, `advance_ns`,
  `virtual_ns`, `effect`, `accesses`, and `inv_fn` on every prefix step, and
  re-verifies the full `enabled_mask` on initialized frames; any observed
  divergence fails closed with `err_replay_divergence` (`40310`). Pass
  `&rep.failing_trace` by pointer to `replay_dpor_trace` (never shallow-copy
  and destroy `failing_trace` separately from `rep.destroy()`).
- **Budget honesty:** Reaching `max_schedules` or truncating any trace at
  `max_steps` sets `budget_exhausted = true` and returns `.inconclusive_budget`
  (when 0 violations were found) rather than `.completed_all`.

## Epistemic Limits

- Bounded WGL linearizability verifies only the recorded `History` (up to
  `max_linearizability_ops` operations and `max_search_steps`); passing does
  not prove linearizability for all executions or weak memory models (ARM/x86
  store-buffer reorderings require real multi-core stress and TSan runs).
- Controlled cooperative scheduling and Source-DPOR do not substitute for real
  multi-threaded execution under `run_stress` and `make tsan`.
- **DPOR completeness contract:** Without budget truncation (`budget_exhausted
  == false`), `.dpor_sleep_sets` (which also races events against transitions
  suppressed in inherited sleep sets) is designed to preserve reachable
  terminal/deadlock states and local assertion failures relative to
  `.exhaustive_none` **provided** `reset_fn`/`probe_fn`/`step_fn` are pure and
  deterministic and every shared resource read, written, inspected by an enabled
  guard, or awaited while blocked is accurately declared (or conservatively
  tagged `.opaque_global`). An ephemeral intermediate `inv_fn` predicate
  spanning two *disjoint* resources requires declaring a shared conflict or
  `.opaque_global` to remain observable to DPOR; dynamic conditional models
  beyond verified finite suites remain subject to these dependency assumptions.
- Fairness and general liveness cannot be proved by bounded step budgets.
