module concurrent

import base.clock
import base.errors
import check
import memory
import time

// Maximum actors supported by bounded DPOR (u64 bitmask representation).
pub const max_dpor_actors = 64

// Maximum explicit ResourceAccess entries declared by a single DPOR step or blocked probe.
pub const max_dpor_step_accesses = 8

// Maximum step depth per trace supported by bounded DPOR.
pub const max_dpor_steps = 1024

// AccessKind classifies how a DPOR transition accesses a resource_id.
pub enum AccessKind {
	unset
	read
	write
	// Unknown or global side-effect on any resource: conservatively conflicts with every other actor.
	opaque
}

// ResourceAccess declares one shared-resource access performed or awaited by an actor step.
pub struct ResourceAccess {
pub:
	resource_id u64
	kind        AccessKind
}

// StepEffect explicitly classifies the dependency footprint of a DPOR step or blocked probe.
// Zero value (.unset) fails closed with err_invalid_operation.
pub enum StepEffect {
	unset
	// Purely thread-local step with zero shared resource accesses (commutes with other non-opaque steps).
	local_pure
	// Explicit list of 1..max_dpor_step_accesses ResourceAccess entries.
	resource_list
	// Conservatively conflicts with every step of every other actor.
	opaque_global
}

// DporAvailability reports whether a non-completed actor is enabled or blocked at the current state.
pub enum DporAvailability {
	unset
	enabled
	blocked
}

// DporProbeResult reports an actor's enabledness without mutating model state.
// When availability == .blocked, block_effect must be .resource_list or .opaque_global
// so DPOR can detect races with the transition(s) keeping the actor blocked.
pub struct DporProbeResult {
pub:
	availability DporAvailability
	block_effect StepEffect
	access_count int
	accesses     [max_dpor_step_accesses]ResourceAccess
}

// DporStepResult reports the outcome and explicit dependency footprint of executing one actor step.
pub struct DporStepResult {
pub:
	status       ActorStepStatus
	advance_ns   u64
	error_code   int
	effect       StepEffect
	access_count int
	accesses     [max_dpor_step_accesses]ResourceAccess
}

// DporReductionPolicy selects between full exhaustive interleaving search and Source-DPOR + Sleep Sets.
pub enum DporReductionPolicy {
	unset
	exhaustive_none
	dpor_sleep_sets
}

// DporStopPolicy controls whether explore_dpor stops at the first violation or explores all schedules.
pub enum DporStopPolicy {
	unset
	stop_on_first_violation
	explore_all
}

// DporStatus reports the terminal outcome of explore_dpor.
pub enum DporStatus {
	unset
	completed_all
	found_violation
	inconclusive_budget
}

// DporProbeFn inspects actor availability at the current state without mutating model state.
pub type DporProbeFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) DporProbeResult

// DporStepFn executes one deterministic step for an enabled actor and declares its resource accesses.
pub type DporStepFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) DporStepResult

// DporTerminalFn is optionally invoked on every non-pruned terminal or truncated trace.
pub type DporTerminalFn = fn (status ScheduleStatus, steps_run int, clk &clock.ManualClock, user_data voidptr)

// DporConfig configures bounded stateful DPOR or exhaustive interleaving exploration.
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

// validate checks all explicit policies and bounds on c.
pub fn (c DporConfig) validate() ! {
	if !c.seed.is_valid() || !c.initial_wall.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid dpor seed or initial_wall')
	}
	if c.reduction == .unset || c.stop_policy == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset dpor reduction or stop_policy')
	}
	if c.actor_count <= 0 || c.actor_count > max_dpor_actors {
		return errors.new_literal(err_invalid_config, .invalid_input, 'dpor actor_count must be in 1..64')
	}
	if c.max_steps <= 0 || c.max_steps > max_dpor_steps {
		return errors.new_literal(err_invalid_config, .invalid_input, 'dpor max_steps must be in 1..1024')
	}
	if c.max_schedules <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'dpor max_schedules must be positive')
	}
	if !memory.check_array_metadata_cap(c.max_steps + 1, u64(sizeof(DporFrame)))
		|| !memory.check_array_metadata_cap((c.max_steps + 1) * c.actor_count, u64(sizeof(DporEvent))) {
		return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'dpor workspace capacity overflow')
	}
}

// DporTrace holds a self-contained replayable witness trace produced by explore_dpor.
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

// destroy frees the recorded choices slice idempotently.
pub fn (mut t DporTrace) destroy() {
	if t.choices.cap > 0 {
		unsafe {
			t.choices.free()
		}
	}
	t = DporTrace{}
}

// DporReplayResult summarizes a verified deterministic replay of a DporTrace.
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

// DporReport holds the aggregate statistics and optional first failing witness trace of explore_dpor.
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

// destroy frees any owned failing_trace idempotently.
pub fn (mut r DporReport) destroy() {
	r.failing_trace.destroy()
	r = DporReport{}
}

// dpor_enabled constructs an enabled DporProbeResult.
pub fn dpor_enabled() DporProbeResult {
	return DporProbeResult{
		availability: .enabled
	}
}

// dpor_blocked_opaque constructs a conservatively conflicting blocked DporProbeResult.
pub fn dpor_blocked_opaque() DporProbeResult {
	return DporProbeResult{
		availability: .blocked
		block_effect: .opaque_global
	}
}

// dpor_blocked_access constructs a blocked DporProbeResult declaring a single awaited resource access.
pub fn dpor_blocked_access(resource_id u64, kind AccessKind) DporProbeResult {
	mut accs := [max_dpor_step_accesses]ResourceAccess{}
	accs[0] = ResourceAccess{
		resource_id: resource_id
		kind:        kind
	}
	return DporProbeResult{
		availability: .blocked
		block_effect: .resource_list
		access_count: 1
		accesses:     accs
	}
}

// dpor_always_enabled is a convenience DporProbeFn for models whose non-completed actors never block.
pub fn dpor_always_enabled(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporProbeResult {
	return dpor_enabled()
}

// dpor_step_local constructs a purely thread-local DporStepResult (no shared resource accesses).
pub fn dpor_step_local(status ActorStepStatus, advance_ns u64, error_code int) DporStepResult {
	return DporStepResult{
		status:     status
		advance_ns: advance_ns
		error_code: error_code
		effect:     .local_pure
	}
}

// dpor_step_opaque constructs a conservatively conflicting global DporStepResult.
pub fn dpor_step_opaque(status ActorStepStatus, advance_ns u64, error_code int) DporStepResult {
	return DporStepResult{
		status:     status
		advance_ns: advance_ns
		error_code: error_code
		effect:     .opaque_global
	}
}

// dpor_step_access constructs a DporStepResult declaring one explicit shared resource access.
pub fn dpor_step_access(status ActorStepStatus, resource_id u64, kind AccessKind) DporStepResult {
	mut accs := [max_dpor_step_accesses]ResourceAccess{}
	accs[0] = ResourceAccess{
		resource_id: resource_id
		kind:        kind
	}
	return DporStepResult{
		status:       status
		effect:       .resource_list
		access_count: 1
		accesses:     accs
	}
}

// dpor_step_access2 constructs a DporStepResult declaring two explicit shared resource accesses.
pub fn dpor_step_access2(status ActorStepStatus, a ResourceAccess, b ResourceAccess) DporStepResult {
	mut accs := [max_dpor_step_accesses]ResourceAccess{}
	accs[0] = a
	accs[1] = b
	return DporStepResult{
		status:       status
		effect:       .resource_list
		access_count: 2
		accesses:     accs
	}
}

struct DporEvent {
	actor_id         int
	outcome          ActorStepStatus
	advance_ns       u64
	virtual_ns       u64
	error_code       int
	effect           StepEffect
	access_count     int
	accesses         [max_dpor_step_accesses]ResourceAccess
	enabled_mask     u64
	enabler_mask     u64
	disabled_mask    u64
	is_terminal_fail bool
}

struct DporFrame {
mut:
	enabled_mask    u64
	done_mask       u64
	backtrack_mask  u64
	sleep_mask      u64
	init_sleep_mask u64
	completed_mask  u64
	initialized     bool
}

fn validate_probe_result(pr DporProbeResult) ! {
	if pr.availability == .unset {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'dpor probe returned unset availability')
	}
	if pr.availability == .enabled {
		if pr.block_effect != .unset || pr.access_count != 0 {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'enabled dpor probe must not declare block_effect or accesses')
		}
		return
	}
	if pr.block_effect == .unset || pr.block_effect == .local_pure {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'blocked dpor probe must declare resource_list or opaque_global')
	}
	if pr.block_effect == .opaque_global {
		if pr.access_count != 0 {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'opaque_global dpor probe must have access_count 0')
		}
		return
	}
	if pr.access_count <= 0 || pr.access_count > max_dpor_step_accesses {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'resource_list dpor probe access_count out of range')
	}
	for i := 0; i < pr.access_count; i++ {
		if pr.accesses[i].kind == .unset {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'dpor probe declared unset resource access kind')
		}
	}
}

fn validate_step_result(res DporStepResult) ! {
	if res.status == .unset || res.status == .blocked {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'enabled dpor actor step returned unset or blocked status')
	}
	if res.advance_ns > u64(max_i64) {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'dpor step advance_ns exceeds max_i64')
	}
	if res.effect == .unset {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'dpor step returned unset StepEffect')
	}
	if res.effect == .local_pure || res.effect == .opaque_global {
		if res.access_count != 0 {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'non-resource_list dpor step must have access_count 0')
		}
		return
	}
	if res.access_count <= 0 || res.access_count > max_dpor_step_accesses {
		return errors.new_literal(err_invalid_operation, .invalid_input, 'resource_list dpor step access_count out of range')
	}
	for i := 0; i < res.access_count; i++ {
		if res.accesses[i].kind == .unset {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'dpor step declared unset resource access kind')
		}
	}
}

fn dpor_step_matches_event(res DporStepResult, ev DporEvent) bool {
	if res.status != ev.outcome || res.advance_ns != ev.advance_ns || res.error_code != ev.error_code
		|| res.effect != ev.effect || res.access_count != ev.access_count {
		return false
	}
	for i := 0; i < res.access_count; i++ {
		if res.accesses[i].resource_id != ev.accesses[i].resource_id
			|| res.accesses[i].kind != ev.accesses[i].kind {
			return false
		}
	}
	return true
}

// dpor_events_dependent reports whether two DPOR events may fail to commute.
// Conservatively returns true on same actor, enabling/disabling edges, terminal failure/invariant steps,
// .opaque_global, any AccessKind.opaque (checked even against .local_pure), any virtual clock advance
// (advance_ns > 0), or R/W / W/W on a shared resource_id.
fn dpor_events_dependent(a DporEvent, b DporEvent) bool {
	if a.actor_id == b.actor_id {
		return true
	}
	if ((a.disabled_mask & (u64(1) << u64(b.actor_id))) != 0)
		|| ((b.disabled_mask & (u64(1) << u64(a.actor_id))) != 0) {
		return true
	}
	if ((a.enabler_mask & (u64(1) << u64(b.actor_id))) != 0)
		|| ((b.enabler_mask & (u64(1) << u64(a.actor_id))) != 0) {
		return true
	}
	if a.is_terminal_fail || b.is_terminal_fail {
		return true
	}
	if a.effect == .opaque_global || b.effect == .opaque_global {
		return true
	}
	// Any step advancing the shared ManualClock writes globally observable clock state.
	if a.advance_ns > 0 || b.advance_ns > 0 {
		return true
	}
	for i := 0; i < a.access_count; i++ {
		if a.accesses[i].kind == .opaque {
			return true
		}
	}
	for j := 0; j < b.access_count; j++ {
		if b.accesses[j].kind == .opaque {
			return true
		}
	}
	if a.effect == .local_pure || b.effect == .local_pure {
		return false
	}
	for i := 0; i < a.access_count; i++ {
		ai := a.accesses[i]
		for j := 0; j < b.access_count; j++ {
			bj := b.accesses[j]
			if ai.resource_id == bj.resource_id {
				if ai.kind == .write || bj.kind == .write {
					return true
				}
			}
		}
	}
	return false
}

fn dpor_recompute_cv_actor(depth int, actor_count int, trace []DporEvent, cv_ev []int, mut cv_actor []int) {
	total := actor_count * actor_count
	for idx := 0; idx < total; idx++ {
		cv_actor[idx] = -1
	}
	for j := 0; j < depth; j++ {
		ja := trace[j].actor_id
		for q := 0; q < actor_count; q++ {
			cv_actor[ja * actor_count + q] = cv_ev[j * actor_count + q]
		}
	}
}

fn dpor_add_backtrack_from_slice(i int, depth int, actor_count int, ev DporEvent, ei_actor_filter int, trace []DporEvent, cv_ev []int, mut in_v []bool, mut frames []DporFrame) {
	start_idx := if ei_actor_filter >= 0 { i + 1 } else { i }
	for j := start_idx; j <= depth; j++ {
		in_v[j] = false
	}
	in_v[depth] = true
	for k := depth; k >= start_idx; k-- {
		if !in_v[k] {
			continue
		}
		ek := if k == depth { ev } else { trace[k] }
		for j := k - 1; j >= start_idx; j-- {
			if in_v[j] {
				continue
			}
			ej := trace[j]
			if ei_actor_filter >= 0 && cv_ev[j * actor_count + ei_actor_filter] >= i {
				continue
			}
			if ej.actor_id == ek.actor_id || dpor_events_dependent(ej, ek) {
				in_v[j] = true
			}
		}
	}
	mut init_mask := u64(0)
	for j := start_idx; j <= depth; j++ {
		if !in_v[j] {
			continue
		}
		mut minimal := true
		if j == depth {
			for k := start_idx; k < depth; k++ {
				if in_v[k] {
					minimal = false
					break
				}
			}
		} else {
			for k := start_idx; k < j; k++ {
				if !in_v[k] {
					continue
				}
				if cv_ev[j * actor_count + trace[k].actor_id] >= k {
					minimal = false
					break
				}
			}
		}
		if minimal {
			ja := if j == depth { ev.actor_id } else { trace[j].actor_id }
			init_mask |= (u64(1) << u64(ja))
		}
	}
	cand := init_mask & frames[i].enabled_mask
	if cand != 0 {
		if (cand & (frames[i].backtrack_mask | frames[i].sleep_mask)) == 0 {
			for a := 0; a < actor_count; a++ {
				if (cand & (u64(1) << u64(a))) != 0 {
					frames[i].backtrack_mask |= (u64(1) << u64(a))
					break
				}
			}
		}
	} else {
		frames[i].backtrack_mask |= (frames[i].enabled_mask & ~frames[i].sleep_mask)
	}
}

// Source-DPOR backtrack update (Abdulla et al., POPL 2014 + Flanagan-Godefroid, POPL 2005):
// given prefix trace[0..depth-1] and candidate event ev (executed at index depth or probed while blocked),
// updates backtrack masks at all racing predecessor states — including races against transitions
// suppressed by inherited sleep sets (init_sleep_mask) so dynamic conditional accesses cannot hide races.
fn dpor_update_backtrack(depth int, actor_count int, ev DporEvent, trace []DporEvent, sleep_ev []DporEvent, cv_ev []int, cv_actor []int, mut in_v []bool, mut frames []DporFrame) {
	act := ev.actor_id
	for i := depth - 1; i >= 0; i-- {
		ei := trace[i]
		if ei.actor_id != act && dpor_events_dependent(ei, ev) {
			if cv_actor[act * actor_count + ei.actor_id] < i {
				dpor_add_backtrack_from_slice(i, depth, actor_count, ev, ei.actor_id, trace,
					cv_ev, mut in_v, mut frames)
			}
		}
		if frames[i].init_sleep_mask != 0 {
			for sa := 0; sa < actor_count; sa++ {
				if (frames[i].init_sleep_mask & (u64(1) << u64(sa))) == 0 || sa == act {
					continue
				}
				sev := sleep_ev[i * actor_count + sa]
				if dpor_events_dependent(sev, ev) {
					dpor_add_backtrack_from_slice(i, depth, actor_count, ev, -1, trace, cv_ev, mut
						in_v, mut frames)
				}
			}
		}
	}
}

fn capture_dpor_trace(cfg DporConfig, trace []DporEvent, len int, terminal_status ScheduleStatus, failed_actor int, failure_code int, final_mono_ns u64) DporTrace {
	mut choices := if len > 0 { []ScheduleChoice{len: len} } else { []ScheduleChoice{} }
	for i := 0; i < len; i++ {
		choices[i] = ScheduleChoice{
			step:       i
			actor_id:   trace[i].actor_id
			outcome:    trace[i].outcome
			advance_ns: trace[i].advance_ns
			virtual_ns: trace[i].virtual_ns
		}
	}
	return DporTrace{
		seed:            cfg.seed
		actor_count:     cfg.actor_count
		max_steps:       cfg.max_steps
		initial_wall:    cfg.initial_wall
		initial_mono_ns: cfg.initial_mono_ns
		terminal_status: terminal_status
		failed_actor:    failed_actor
		failure_code:    failure_code
		final_mono_ns:   final_mono_ns
		choices:         choices
	}
}

fn advance_dpor_clock(mut mclk clock.ManualClock, advance_ns u64) !u64 {
	if advance_ns > 0 {
		mclk.advance(time.Duration(i64(advance_ns))) or {
			errors.destroy_error(err)
			return errors.new_literal(err_invalid_operation, .invalid_input, 'manual clock advance failed')
		}
	}
	return mclk.monotonic_now_ns()
}

fn dpor_sat_mul_u64(a u64, b u64) u64 {
	if a != 0 && b > max_u64 / a {
		return max_u64
	}
	return a * b
}

fn dpor_sat_add_u64(a u64, b u64) u64 {
	if a > max_u64 - b {
		return max_u64
	}
	return a + b
}

// explore_dpor systematically explores interleavings of a deterministic cooperative actor model
// using either exhaustive search (.exhaustive_none) or Source-DPOR + Sleep Sets (.dpor_sleep_sets)
// over explicit ResourceAccess / StepEffect declarations.
//
// Soundness bounds:
// - reset_fn, probe_fn, and step_fn must be pure and deterministic across prefix replays.
// - Every shared resource observed or mutated by an actor step — including any shared guard
//   resource inspected by probe_fn while enabled or awaited while blocked — must be declared
//   in ResourceAccess, or conservatively tagged .opaque_global.
// - DPOR preserves all reachable terminal/deadlock states and local assertion failures whose
//   observed state is declared; ephemeral intermediate invariants across disjoint resources checked
//   by inv_fn require declaring a shared conflict or .opaque_global.
pub fn explore_dpor(cfg DporConfig, reset_fn ResetStateFn, probe_fn DporProbeFn, step_fn DporStepFn, inv_fn InvariantFn, terminal_fn DporTerminalFn, user_data voidptr) !DporReport {
	cfg.validate()!
	if reset_fn == unsafe { nil } || probe_fn == unsafe { nil } || step_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil reset_fn, probe_fn, or step_fn')
	}

	actor_count := cfg.actor_count
	max_steps := cfg.max_steps
	use_dpor := cfg.reduction == .dpor_sleep_sets
	// Defensive sleep-pruned cap prevents unbounded spin under adversarial callbacks while staying huge for valid models.
	max_sleep_pruned := dpor_sat_add_u64(dpor_sat_mul_u64(dpor_sat_mul_u64(u64(cfg.max_schedules),
		u64(actor_count)), u64(max_steps)), u64(64))

	// Construct the fallible clock BEFORE allocating workspace arrays so any error leaks 0 bytes.
	clk_val := clock.new_manual_clock(cfg.initial_wall, cfg.initial_mono_ns)!
	mut mclk := &clock.ManualClock{
		...clk_val
	}
	mut frames := []DporFrame{len: max_steps + 1}
	mut trace := []DporEvent{len: max_steps + 1}
	mut actor_steps := []int{len: actor_count}
	mut sleep_ev := []DporEvent{len: (max_steps + 1) * actor_count}
	mut cv_ev := []int{len: (max_steps + 1) * actor_count, init: -1}
	mut cv_actor := []int{len: actor_count * actor_count, init: -1}
	mut in_v := []bool{len: max_steps + 1}
	mut blocked_probes := []DporProbeResult{len: actor_count}
	mut has_failing_trace := false
	mut failing_trace := DporTrace{}
	mut transfer_trace := false

	defer {
		mclk.destroy()
		unsafe { free(mclk) }
		if !transfer_trace && has_failing_trace {
			failing_trace.destroy()
		}
		unsafe {
			frames.free()
			trace.free()
			actor_steps.free()
			sleep_ev.free()
			cv_ev.free()
			cv_actor.free()
			in_v.free()
			blocked_probes.free()
		}
	}

	mut schedules_run := 0
	mut steps_executed := u64(0)
	mut sleep_pruned := u64(0)
	mut deadlocks_found := 0
	mut violations_found := 0
	mut step_budget_exhausted := 0
	mut budget_hit := false
	mut stop_now := false

	mut depth := 0
	mut need_replay := true

	for depth >= 0 && !stop_now {
		if need_replay {
			mclk.destroy()
			new_clk := clock.new_manual_clock(cfg.initial_wall, cfg.initial_mono_ns)!
			unsafe {
				*mclk = new_clk
			}
			reset_fn(cfg.seed, user_data)!
			for a := 0; a < actor_count; a++ {
				actor_steps[a] = 0
			}
			for i := 0; i < depth; i++ {
				act := trace[i].actor_id
				pr := probe_fn(act, actor_steps[act], mclk, user_data)
				validate_probe_result(pr)!
				if pr.availability != .enabled {
					return errors.new_literal(err_replay_divergence, .conflict, 'actor availability diverged during dpor prefix replay')
				}
				rres := step_fn(act, actor_steps[act], mclk, user_data)
				validate_step_result(rres)!
				if !dpor_step_matches_event(rres, trace[i]) {
					return errors.new_literal(err_replay_divergence, .conflict, 'actor step diverged during dpor prefix replay')
				}
				vns := advance_dpor_clock(mut mclk, rres.advance_ns)!
				if vns != trace[i].virtual_ns {
					return errors.new_literal(err_replay_divergence, .conflict, 'virtual clock diverged during dpor prefix replay')
				}
				if inv_fn != unsafe { nil } && !inv_fn(i, mclk, user_data) {
					return errors.new_literal(err_replay_divergence, .conflict, 'invariant diverged during dpor prefix replay')
				}
				actor_steps[act]++
			}
			// Re-verify full enabled set on an already-initialized backtrack frame to catch reset-dependent probes.
			if frames[depth].initialized {
				comp_mask := frames[depth].completed_mask
				mut reprobed_en := u64(0)
				for a := 0; a < actor_count; a++ {
					if (comp_mask & (u64(1) << u64(a))) != 0 {
						continue
					}
					pr := probe_fn(a, actor_steps[a], mclk, user_data)
					validate_probe_result(pr)!
					if pr.availability == .enabled {
						reprobed_en |= (u64(1) << u64(a))
					}
				}
				if reprobed_en != frames[depth].enabled_mask {
					return errors.new_literal(err_replay_divergence, .conflict, 'enabled actor set diverged during dpor prefix replay')
				}
			}
			need_replay = false
		}

		if !frames[depth].initialized {
			comp_mask := frames[depth].completed_mask
			mut en := u64(0)
			mut blocked_mask := u64(0)
			mut all_done := true
			for a := 0; a < actor_count; a++ {
				if (comp_mask & (u64(1) << u64(a))) != 0 {
					continue
				}
				all_done = false
				pr := probe_fn(a, actor_steps[a], mclk, user_data)
				validate_probe_result(pr)!
				if pr.availability == .enabled {
					en |= (u64(1) << u64(a))
				} else {
					blocked_mask |= (u64(1) << u64(a))
					blocked_probes[a] = pr
				}
			}
			frames[depth].enabled_mask = en
			frames[depth].done_mask = 0
			frames[depth].init_sleep_mask = frames[depth].sleep_mask
			frames[depth].initialized = true

			if use_dpor && blocked_mask != 0 && depth > 0 {
				dpor_recompute_cv_actor(depth, actor_count, trace, cv_ev, mut cv_actor)
				for a := 0; a < actor_count; a++ {
					if (blocked_mask & (u64(1) << u64(a))) == 0 {
						continue
					}
					pr := blocked_probes[a]
					bev := DporEvent{
						actor_id:     a
						effect:       pr.block_effect
						access_count: pr.access_count
						accesses:     pr.accesses
					}
					dpor_update_backtrack(depth, actor_count, bev, trace, sleep_ev, cv_ev,
						cv_actor, mut in_v, mut frames)
				}
			}

			if all_done {
				schedules_run++
				if terminal_fn != unsafe { nil } {
					terminal_fn(.completed, depth, mclk, user_data)
				}
				frames[depth] = DporFrame{}
				depth--
				need_replay = true
				continue
			}

			if en == 0 {
				schedules_run++
				deadlocks_found++
				violations_found++
				if !has_failing_trace {
					failing_trace = capture_dpor_trace(cfg, trace, depth, .deadlocked, -1, 0,
						mclk.monotonic_now_ns())
					has_failing_trace = true
				}
				if terminal_fn != unsafe { nil } {
					terminal_fn(.deadlocked, depth, mclk, user_data)
				}
				if cfg.stop_policy == .stop_on_first_violation {
					stop_now = true
					break
				}
				frames[depth] = DporFrame{}
				depth--
				need_replay = true
				continue
			}

			if depth >= max_steps {
				schedules_run++
				step_budget_exhausted++
				if terminal_fn != unsafe { nil } {
					terminal_fn(.step_budget_exhausted, depth, mclk, user_data)
				}
				frames[depth] = DporFrame{}
				depth--
				need_replay = true
				continue
			}

			if use_dpor {
				avail := en & ~frames[depth].sleep_mask
				if avail == 0 {
					sleep_pruned++
					if sleep_pruned >= max_sleep_pruned {
						budget_hit = true
						stop_now = true
						break
					}
					frames[depth] = DporFrame{}
					depth--
					need_replay = true
					continue
				}
				mut pick := -1
				for a := 0; a < actor_count; a++ {
					if (avail & (u64(1) << u64(a))) != 0 {
						pick = a
						break
					}
				}
				frames[depth].backtrack_mask = u64(1) << u64(pick)
			} else {
				frames[depth].backtrack_mask = en
			}
		}

		mut todo := frames[depth].backtrack_mask & ~frames[depth].done_mask
		if use_dpor {
			todo &= ~frames[depth].sleep_mask
		}
		if todo == 0 {
			frames[depth] = DporFrame{}
			depth--
			need_replay = true
			continue
		}

		if schedules_run >= cfg.max_schedules {
			budget_hit = true
			stop_now = true
			break
		}

		mut act := -1
		for a := 0; a < actor_count; a++ {
			if (todo & (u64(1) << u64(a))) != 0 {
				act = a
				break
			}
		}
		frames[depth].done_mask |= (u64(1) << u64(act))

		res := step_fn(act, actor_steps[act], mclk, user_data)
		validate_step_result(res)!
		vns := advance_dpor_clock(mut mclk, res.advance_ns)!
		steps_executed++
		actor_steps[act]++

		inv_violated := res.status != .failed && inv_fn != unsafe { nil }
			&& !inv_fn(depth, mclk, user_data)
		is_term_fail := res.status == .failed || inv_violated

		mut next_comp := frames[depth].completed_mask
		if res.status == .completed || is_term_fail {
			next_comp |= (u64(1) << u64(act))
		}

		mut next_en := u64(0)
		if !is_term_fail {
			for a := 0; a < actor_count; a++ {
				if (next_comp & (u64(1) << u64(a))) != 0 {
					continue
				}
				pr := probe_fn(a, actor_steps[a], mclk, user_data)
				validate_probe_result(pr)!
				if pr.availability == .enabled {
					next_en |= (u64(1) << u64(a))
				}
			}
		}
		en_before := frames[depth].enabled_mask
		newly_enabled := if is_term_fail {
			u64(0)
		} else {
			next_en & ~en_before & ~(u64(1) << u64(act))
		}
		newly_disabled := if is_term_fail {
			u64(0)
		} else {
			en_before & ~next_en & ~(u64(1) << u64(act))
		}

		ev := DporEvent{
			actor_id:         act
			outcome:          res.status
			advance_ns:       res.advance_ns
			virtual_ns:       vns
			error_code:       res.error_code
			effect:           res.effect
			access_count:     res.access_count
			accesses:         res.accesses
			enabled_mask:     en_before
			enabler_mask:     newly_enabled
			disabled_mask:    newly_disabled
			is_terminal_fail: is_term_fail
		}
		trace[depth] = ev

		if use_dpor {
			if !is_term_fail {
				sleep_ev[depth * actor_count + act] = ev
			}
			for q := 0; q < actor_count; q++ {
				cv_ev[depth * actor_count + q] = -1
			}
			for j := 0; j < depth; j++ {
				ej := trace[j]
				if ej.actor_id == act || dpor_events_dependent(ej, ev) {
					for q := 0; q < actor_count; q++ {
						if cv_ev[j * actor_count + q] > cv_ev[depth * actor_count + q] {
							cv_ev[depth * actor_count + q] = cv_ev[j * actor_count + q]
						}
					}
				}
			}
			cv_ev[depth * actor_count + act] = depth

			dpor_recompute_cv_actor(depth, actor_count, trace, cv_ev, mut cv_actor)
			dpor_update_backtrack(depth, actor_count, ev, trace, sleep_ev, cv_ev, cv_actor, mut
				in_v, mut frames)

			if newly_disabled != 0 {
				frames[depth].backtrack_mask |= (newly_disabled & ~frames[depth].sleep_mask)
			}
		}

		if res.status == .failed {
			schedules_run++
			violations_found++
			if !has_failing_trace {
				failing_trace = capture_dpor_trace(cfg, trace, depth + 1, .actor_failed, act,
					res.error_code, vns)
				has_failing_trace = true
			}
			if terminal_fn != unsafe { nil } {
				terminal_fn(.actor_failed, depth + 1, mclk, user_data)
			}
			if cfg.stop_policy == .stop_on_first_violation {
				stop_now = true
				break
			}
			if use_dpor {
				// Terminal failures are non-commuting: backtrack all other enabled non-sleeping actors
				// and never put the failed transition into sleep_mask.
				frames[depth].backtrack_mask |= (frames[depth].enabled_mask & ~frames[depth].sleep_mask)
			}
			need_replay = true
			continue
		}

		if inv_violated {
			schedules_run++
			violations_found++
			if !has_failing_trace {
				failing_trace = capture_dpor_trace(cfg, trace, depth + 1, .invariant_violated, -1,
					0, vns)
				has_failing_trace = true
			}
			if terminal_fn != unsafe { nil } {
				terminal_fn(.invariant_violated, depth + 1, mclk, user_data)
			}
			if cfg.stop_policy == .stop_on_first_violation {
				stop_now = true
				break
			}
			if use_dpor {
				frames[depth].backtrack_mask |= (frames[depth].enabled_mask & ~frames[depth].sleep_mask)
			}
			need_replay = true
			continue
		}

		mut child_sleep := u64(0)
		if use_dpor {
			for a := 0; a < actor_count; a++ {
				if (frames[depth].sleep_mask & (u64(1) << u64(a))) != 0 {
					sev := sleep_ev[depth * actor_count + a]
					if !dpor_events_dependent(sev, ev) && (next_en & (u64(1) << u64(a))) != 0 {
						child_sleep |= (u64(1) << u64(a))
						sleep_ev[(depth + 1) * actor_count + a] = sev
					}
				}
			}
			frames[depth].sleep_mask |= (u64(1) << u64(act))
		}

		depth++
		frames[depth] = DporFrame{
			completed_mask: next_comp
			sleep_mask:     child_sleep
		}
	}

	budget_exhausted := budget_hit || step_budget_exhausted > 0
	status := if violations_found > 0 {
		DporStatus.found_violation
	} else if budget_exhausted {
		DporStatus.inconclusive_budget
	} else {
		DporStatus.completed_all
	}
	transfer_trace = has_failing_trace
	return DporReport{
		status:                status
		passed:                status == .completed_all
		budget_exhausted:      budget_exhausted
		schedules_run:         schedules_run
		steps_executed:        steps_executed
		sleep_pruned:          sleep_pruned
		deadlocks_found:       deadlocks_found
		violations_found:      violations_found
		step_budget_exhausted: step_budget_exhausted
		has_failing_trace:     has_failing_trace
		failing_trace:         failing_trace
	}
}

// replay_dpor_trace deterministically replays a recorded DporTrace and fails closed on any divergence.
pub fn replay_dpor_trace(trace &DporTrace, reset_fn ResetStateFn, probe_fn DporProbeFn, step_fn DporStepFn, inv_fn InvariantFn, user_data voidptr) !DporReplayResult {
	if trace == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'nil dpor trace')
	}
	if reset_fn == unsafe { nil } || probe_fn == unsafe { nil } || step_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil reset_fn, probe_fn, or step_fn')
	}
	if !trace.seed.is_valid() || !trace.initial_wall.is_valid()
		|| trace.terminal_status == .unset || trace.actor_count <= 0
		|| trace.actor_count > max_dpor_actors || trace.max_steps <= 0
		|| trace.max_steps > max_dpor_steps {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid dpor trace metadata')
	}
	if trace.choices.len > trace.max_steps {
		return errors.new_literal(err_replay_divergence, .conflict, 'dpor trace choices exceed max_steps')
	}

	clk_val := clock.new_manual_clock(trace.initial_wall, trace.initial_mono_ns)!
	mut mclk := &clock.ManualClock{
		...clk_val
	}
	defer {
		mclk.destroy()
		unsafe { free(mclk) }
	}
	reset_fn(trace.seed, user_data)!

	mut completed := []bool{len: trace.actor_count, init: false}
	mut actor_steps := []int{len: trace.actor_count, init: 0}
	defer {
		unsafe {
			completed.free()
			actor_steps.free()
		}
	}

	mut actors_completed := 0
	for idx, ch in trace.choices {
		if ch.step != idx || ch.actor_id < 0 || ch.actor_id >= trace.actor_count
			|| completed[ch.actor_id] {
			return errors.new_literal(err_replay_divergence, .conflict, 'invalid or out-of-order dpor trace choice')
		}
		if ch.outcome == .unset || ch.outcome == .blocked {
			return errors.new_literal(err_replay_divergence, .conflict, 'non-executable outcome in dpor trace choice')
		}
		pr := probe_fn(ch.actor_id, actor_steps[ch.actor_id], mclk, user_data)
		validate_probe_result(pr)!
		if pr.availability != .enabled {
			return errors.new_literal(err_replay_divergence, .conflict, 'actor not enabled during dpor trace replay')
		}
		res := step_fn(ch.actor_id, actor_steps[ch.actor_id], mclk, user_data)
		validate_step_result(res)!
		if res.status != ch.outcome || res.advance_ns != ch.advance_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'actor step diverged from recorded dpor trace')
		}
		vns := advance_dpor_clock(mut mclk, res.advance_ns)!
		if vns != ch.virtual_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'virtual clock diverged from recorded dpor trace')
		}
		actor_steps[ch.actor_id]++

		if res.status == .failed {
			if idx + 1 != trace.choices.len || trace.terminal_status != .actor_failed
				|| trace.failed_actor != ch.actor_id || trace.failure_code != res.error_code
				|| trace.final_mono_ns != vns {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal actor_failed diverged from dpor trace')
			}
			return DporReplayResult{
				status:           .actor_failed
				passed:           false
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     ch.actor_id
				failure_code:     res.error_code
				final_mono_ns:    vns
			}
		}
		if res.status == .completed {
			completed[ch.actor_id] = true
			actors_completed++
		}
		if inv_fn != unsafe { nil } && !inv_fn(idx, mclk, user_data) {
			if idx + 1 != trace.choices.len || trace.terminal_status != .invariant_violated
				|| trace.failed_actor != -1 || trace.failure_code != 0
				|| trace.final_mono_ns != vns {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal invariant_violated diverged from dpor trace')
			}
			return DporReplayResult{
				status:           .invariant_violated
				passed:           false
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     -1
				failure_code:     0
				final_mono_ns:    vns
			}
		}
		if actors_completed == trace.actor_count {
			if idx + 1 != trace.choices.len || trace.terminal_status != .completed
				|| trace.failed_actor != -1 || trace.failure_code != 0
				|| trace.final_mono_ns != vns {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal completed diverged from dpor trace')
			}
			return DporReplayResult{
				status:           .completed
				passed:           true
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     -1
				failure_code:     0
				final_mono_ns:    vns
			}
		}
	}

	final_ns := mclk.monotonic_now_ns()
	// Match explore_dpor terminal precedence: check whether all remaining incomplete actors
	// are genuinely blocked (deadlocked) BEFORE classifying max_steps exhaustion.
	mut any_enabled := false
	for a := 0; a < trace.actor_count; a++ {
		if completed[a] {
			continue
		}
		pr := probe_fn(a, actor_steps[a], mclk, user_data)
		validate_probe_result(pr)!
		if pr.availability == .enabled {
			any_enabled = true
			break
		}
	}
	if !any_enabled {
		if trace.terminal_status != .deadlocked || trace.failed_actor != -1
			|| trace.failure_code != 0 || trace.final_mono_ns != final_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'terminal deadlocked diverged from dpor trace')
		}
		return DporReplayResult{
			status:           .deadlocked
			passed:           false
			steps_run:        trace.choices.len
			actors_completed: actors_completed
			failed_actor:     -1
			failure_code:     0
			final_mono_ns:    final_ns
		}
	}
	if trace.choices.len == trace.max_steps {
		if trace.terminal_status != .step_budget_exhausted || trace.failed_actor != -1
			|| trace.failure_code != 0 || trace.final_mono_ns != final_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'terminal step_budget_exhausted diverged from dpor trace')
		}
		return DporReplayResult{
			status:           .step_budget_exhausted
			passed:           false
			steps_run:        trace.max_steps
			actors_completed: actors_completed
			failed_actor:     -1
			failure_code:     0
			final_mono_ns:    final_ns
		}
	}
	return errors.new_literal(err_replay_divergence, .conflict, 'truncated non-terminal dpor trace')
}
