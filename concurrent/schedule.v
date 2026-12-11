module concurrent

import base.clock
import base.errors
import check
import kernels.random
import memory
import time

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

pub type ActorStepFn = fn (actor_id int, actor_step int, clk &clock.ManualClock, user_data voidptr) ActorStepResult

pub type InvariantFn = fn (step int, clk &clock.ManualClock, user_data voidptr) bool

pub type ResetStateFn = fn (seed check.Seed, user_data voidptr) !

pub struct ScheduleConfig {
pub:
	seed            check.Seed
	policy          SchedulePolicy
	actor_count     int
	max_steps       int
	bug_depth       int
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

// destroy frees the recorded choices slice idempotently.
pub fn (mut s Schedule) destroy() {
	if s.choices.len > 0 || s.choices.cap > 0 {
		unsafe { s.choices.free() }
	}
	s = Schedule{}
}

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

// destroy frees the underlying Schedule idempotently.
pub fn (mut r ScheduleReport) destroy() {
	r.schedule.destroy()
	r = ScheduleReport{}
}

pub enum ExplorationStatus {
	unset
	completed_all
	found_violation
	inconclusive_budget
}

pub struct ExplorationReport {
pub:
	status           ExplorationStatus
	schedules_run    int
	budget_exhausted int
	passed           bool
	failing_index    int
	failing_seed     check.Seed
pub mut:
	failing_report ScheduleReport
}

// destroy frees the failing_report owned by r idempotently.
pub fn (mut r ExplorationReport) destroy() {
	r.failing_report.destroy()
	r = ExplorationReport{}
}

fn validate_schedule_cfg(cfg ScheduleConfig) ! {
	if !cfg.seed.is_valid() || cfg.policy == .unset || cfg.actor_count <= 0
		|| cfg.max_steps <= 0 || !cfg.initial_wall.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid schedule configuration')
	}
	if cfg.policy == .pct_bug_depth {
		if cfg.bug_depth < 1 || cfg.bug_depth - 1 > cfg.max_steps {
			return errors.new_literal(err_invalid_config, .invalid_input, 'invalid pct bug_depth')
		}
	} else if cfg.bug_depth != 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'bug_depth must be 0 when policy is not pct_bug_depth')
	}
	if !memory.check_array_metadata_cap(cfg.actor_count, u64(sizeof(int)))
		|| !memory.check_array_metadata_cap(cfg.max_steps, u64(sizeof(ScheduleChoice))) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'schedule capacity overflow')
	}
}

fn shuffle_actors(mut rng random.Rng, mut arr []int) ! {
	for i := arr.len - 1; i > 0; i-- {
		j := int(rng.next_u64_bounded(u64(i + 1))!)
		tmp := arr[i]
		arr[i] = arr[j]
		arr[j] = tmp
	}
}

fn build_schedule(cfg ScheduleConfig, terminal_status ScheduleStatus, failed_actor int, failure_code int, choices []ScheduleChoice) Schedule {
	return Schedule{
		seed:            cfg.seed
		policy:          cfg.policy
		actor_count:     cfg.actor_count
		max_steps:       cfg.max_steps
		bug_depth:       cfg.bug_depth
		initial_wall:    cfg.initial_wall
		initial_mono_ns: cfg.initial_mono_ns
		terminal_status: terminal_status
		failed_actor:    failed_actor
		failure_code:    failure_code
		choices:         choices
	}
}

// run_schedule executes actors deterministically under cfg using a runner-owned ManualClock.
pub fn run_schedule(cfg ScheduleConfig, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ScheduleReport {
	validate_schedule_cfg(cfg)!
	if step_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil step_fn')
	}
	r_val := cfg.seed.rng()!
	mut rng_box := &random.Rng{
		...r_val
	}
	defer {
		unsafe { free(rng_box) }
	}
	return run_schedule_with_rng(cfg, mut rng_box, step_fn, inv_fn, user_data)
}

fn run_schedule_with_rng(cfg ScheduleConfig, mut rng random.Rng, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ScheduleReport {
	mut mclk := clock.new_manual_clock(cfg.initial_wall, cfg.initial_mono_ns)!
	defer {
		mclk.destroy()
	}

	mut completed := []bool{len: cfg.actor_count, init: false}
	defer {
		unsafe { completed.free() }
	}
	mut actor_steps := []int{len: cfg.actor_count, init: 0}
	defer {
		unsafe { actor_steps.free() }
	}
	mut order := []int{cap: cfg.actor_count}
	defer {
		unsafe { order.free() }
	}
	for a := 0; a < cfg.actor_count; a++ {
		order << a
	}

	change_count := if cfg.policy == .pct_bug_depth { cfg.bug_depth - 1 } else { 0 }
	mut change_steps := []int{len: change_count, init: 0}
	defer {
		unsafe { change_steps.free() }
	}
	if cfg.policy == .pct_bug_depth {
		shuffle_actors(mut rng, mut order)!
		if change_count > 0 {
			rng.sample_indices_into(cfg.max_steps, mut change_steps)!
		}
	}

	mut choices := []ScheduleChoice{cap: cfg.max_steps}
	mut transfer_choices := false
	defer {
		if !transfer_choices {
			unsafe { choices.free() }
		}
	}

	mut rr_cursor := 0
	mut actors_completed := 0

	for step := 0; step < cfg.max_steps; step++ {
		mut is_pct_change := false
		if cfg.policy == .round_robin {
			unsafe {
				order.len = 0
			}
			for off := 0; off < cfg.actor_count; off++ {
				cand := (rr_cursor + off) % cfg.actor_count
				if !completed[cand] {
					order << cand
				}
			}
		} else if cfg.policy == .random_seeded {
			unsafe {
				order.len = 0
			}
			for a := 0; a < cfg.actor_count; a++ {
				if !completed[a] {
					order << a
				}
			}
			shuffle_actors(mut rng, mut order)!
		} else if cfg.policy == .pct_bug_depth {
			for cs in change_steps {
				if cs == step {
					is_pct_change = true
					break
				}
			}
		}

		mut stepped := false
		for a in order {
			if completed[a] {
				continue
			}
			res := step_fn(a, actor_steps[a], &mclk, user_data)
			if res.status == .unset {
				return errors.new_literal(err_invalid_operation, .invalid_input, 'actor step returned unset status')
			}
			if res.status == .blocked {
				if res.advance_ns != 0 {
					return errors.new_literal(err_invalid_operation, .invalid_input, 'blocked actor step must not advance clock')
				}
				continue
			}
			if res.advance_ns > u64(max_i64) {
				return errors.new_literal(err_invalid_operation, .invalid_input, 'advance_ns exceeds max_i64')
			}
			if res.advance_ns > 0 {
				mclk.advance(time.Duration(i64(res.advance_ns))) or {
					errors.destroy_error(err)
					return errors.new_literal(err_invalid_operation, .invalid_input, 'manual clock advance failed')
				}
			}
			vns := mclk.monotonic_now_ns()
			choices << ScheduleChoice{
				step:       step
				actor_id:   a
				outcome:    res.status
				advance_ns: res.advance_ns
				virtual_ns: vns
			}
			actor_steps[a]++
			if cfg.policy == .round_robin {
				rr_cursor = (a + 1) % cfg.actor_count
			} else if is_pct_change {
				mut sel_idx := -1
				for idx := 0; idx < order.len; idx++ {
					if order[idx] == a {
						sel_idx = idx
						break
					}
				}
				if sel_idx >= 0 && sel_idx + 1 < order.len {
					for idx := sel_idx; idx + 1 < order.len; idx++ {
						order[idx] = order[idx + 1]
					}
					order[order.len - 1] = a
				}
			}
			stepped = true

			if res.status == .failed {
				transfer_choices = true
				return ScheduleReport{
					status:           .actor_failed
					passed:           false
					seed:             cfg.seed
					steps_run:        step + 1
					actors_completed: actors_completed
					failed_actor:     a
					failure_code:     res.error_code
					final_mono_ns:    vns
					schedule:         build_schedule(cfg, .actor_failed, a, res.error_code, choices)
				}
			}
			if res.status == .completed {
				completed[a] = true
				actors_completed++
			}
			if inv_fn != unsafe { nil } && !inv_fn(step, &mclk, user_data) {
				transfer_choices = true
				return ScheduleReport{
					status:           .invariant_violated
					passed:           false
					seed:             cfg.seed
					steps_run:        step + 1
					actors_completed: actors_completed
					failed_actor:     -1
					failure_code:     0
					final_mono_ns:    vns
					schedule:         build_schedule(cfg, .invariant_violated, -1, 0, choices)
				}
			}
			if actors_completed == cfg.actor_count {
				transfer_choices = true
				return ScheduleReport{
					status:           .completed
					passed:           true
					seed:             cfg.seed
					steps_run:        step + 1
					actors_completed: actors_completed
					failed_actor:     -1
					failure_code:     0
					final_mono_ns:    vns
					schedule:         build_schedule(cfg, .completed, -1, 0, choices)
				}
			}
			break
		}

		if !stepped {
			transfer_choices = true
			return ScheduleReport{
				status:           .deadlocked
				passed:           false
				seed:             cfg.seed
				steps_run:        step
				actors_completed: actors_completed
				failed_actor:     -1
				failure_code:     0
				final_mono_ns:    mclk.monotonic_now_ns()
				schedule:         build_schedule(cfg, .deadlocked, -1, 0, choices)
			}
		}
	}

	transfer_choices = true
	return ScheduleReport{
		status:           .step_budget_exhausted
		passed:           false
		seed:             cfg.seed
		steps_run:        cfg.max_steps
		actors_completed: actors_completed
		failed_actor:     -1
		failure_code:     0
		final_mono_ns:    mclk.monotonic_now_ns()
		schedule:         build_schedule(cfg, .step_budget_exhausted, -1, 0, choices)
	}
}

// replay_schedule deterministically replays a recorded Schedule and fails closed on divergence.
pub fn replay_schedule(schedule &Schedule, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ScheduleReport {
	if schedule == unsafe { nil } {
		return errors.new_literal(err_uninitialized, .invalid_input, 'nil schedule')
	}
	if step_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil step_fn')
	}
	if schedule.terminal_status == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'schedule terminal_status is unset')
	}
	cfg := ScheduleConfig{
		seed:            schedule.seed
		policy:          schedule.policy
		actor_count:     schedule.actor_count
		max_steps:       schedule.max_steps
		bug_depth:       schedule.bug_depth
		initial_wall:    schedule.initial_wall
		initial_mono_ns: schedule.initial_mono_ns
	}
	validate_schedule_cfg(cfg)!
	if schedule.choices.len > schedule.max_steps {
		return errors.new_literal(err_replay_divergence, .conflict, 'schedule choices exceed max_steps')
	}

	mut mclk := clock.new_manual_clock(schedule.initial_wall, schedule.initial_mono_ns)!
	defer {
		mclk.destroy()
	}

	mut completed := []bool{len: schedule.actor_count, init: false}
	defer {
		unsafe { completed.free() }
	}
	mut actor_steps := []int{len: schedule.actor_count, init: 0}
	defer {
		unsafe { actor_steps.free() }
	}
	mut out_choices := []ScheduleChoice{cap: schedule.choices.len}
	mut transfer_choices := false
	defer {
		if !transfer_choices {
			unsafe { out_choices.free() }
		}
	}

	mut actors_completed := 0
	for idx, ch in schedule.choices {
		if ch.step != idx || ch.actor_id < 0 || ch.actor_id >= schedule.actor_count
			|| completed[ch.actor_id] {
			return errors.new_literal(err_replay_divergence, .conflict, 'invalid or out-of-order schedule choice')
		}
		if ch.outcome == .unset || ch.outcome == .blocked {
			return errors.new_literal(err_replay_divergence, .conflict, 'non-executable outcome in schedule choice')
		}
		res := step_fn(ch.actor_id, actor_steps[ch.actor_id], &mclk, user_data)
		if res.status != ch.outcome || res.advance_ns != ch.advance_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'actor step diverged from recorded schedule')
		}
		if res.advance_ns > u64(max_i64) {
			return errors.new_literal(err_invalid_operation, .invalid_input, 'advance_ns exceeds max_i64')
		}
		if res.advance_ns > 0 {
			mclk.advance(time.Duration(i64(res.advance_ns))) or {
				errors.destroy_error(err)
				return errors.new_literal(err_invalid_operation, .invalid_input, 'manual clock advance failed during replay')
			}
		}
		vns := mclk.monotonic_now_ns()
		if vns != ch.virtual_ns {
			return errors.new_literal(err_replay_divergence, .conflict, 'virtual clock diverged from recorded schedule')
		}
		out_choices << ScheduleChoice{
			step:       idx
			actor_id:   ch.actor_id
			outcome:    res.status
			advance_ns: res.advance_ns
			virtual_ns: vns
		}
		actor_steps[ch.actor_id]++

		if res.status == .failed {
			if idx + 1 != schedule.choices.len {
				return errors.new_literal(err_replay_divergence, .conflict, 'schedule continued past actor failure')
			}
			if schedule.terminal_status != .actor_failed || schedule.failed_actor != ch.actor_id
				|| schedule.failure_code != res.error_code {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal verdict diverged from recorded schedule')
			}
			transfer_choices = true
			return ScheduleReport{
				status:           .actor_failed
				passed:           false
				seed:             schedule.seed
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     ch.actor_id
				failure_code:     res.error_code
				final_mono_ns:    vns
				schedule:         build_schedule(cfg, .actor_failed, ch.actor_id, res.error_code, out_choices)
			}
		}
		if res.status == .completed {
			completed[ch.actor_id] = true
			actors_completed++
		}
		if inv_fn != unsafe { nil } && !inv_fn(idx, &mclk, user_data) {
			if idx + 1 != schedule.choices.len {
				return errors.new_literal(err_replay_divergence, .conflict, 'schedule continued past invariant violation')
			}
			if schedule.terminal_status != .invariant_violated || schedule.failed_actor != -1
				|| schedule.failure_code != 0 {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal verdict diverged from recorded schedule')
			}
			transfer_choices = true
			return ScheduleReport{
				status:           .invariant_violated
				passed:           false
				seed:             schedule.seed
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     -1
				failure_code:     0
				final_mono_ns:    vns
				schedule:         build_schedule(cfg, .invariant_violated, -1, 0, out_choices)
			}
		}
		if actors_completed == schedule.actor_count {
			if idx + 1 != schedule.choices.len {
				return errors.new_literal(err_replay_divergence, .conflict, 'schedule continued past completion')
			}
			if schedule.terminal_status != .completed || schedule.failed_actor != -1
				|| schedule.failure_code != 0 {
				return errors.new_literal(err_replay_divergence, .conflict, 'terminal verdict diverged from recorded schedule')
			}
			transfer_choices = true
			return ScheduleReport{
				status:           .completed
				passed:           true
				seed:             schedule.seed
				steps_run:        idx + 1
				actors_completed: actors_completed
				failed_actor:     -1
				failure_code:     0
				final_mono_ns:    vns
				schedule:         build_schedule(cfg, .completed, -1, 0, out_choices)
			}
		}
	}

	if schedule.choices.len == schedule.max_steps {
		if schedule.terminal_status != .step_budget_exhausted || schedule.failed_actor != -1
			|| schedule.failure_code != 0 {
			return errors.new_literal(err_replay_divergence, .conflict, 'terminal verdict diverged from recorded schedule')
		}
		transfer_choices = true
		return ScheduleReport{
			status:           .step_budget_exhausted
			passed:           false
			seed:             schedule.seed
			steps_run:        schedule.max_steps
			actors_completed: actors_completed
			failed_actor:     -1
			failure_code:     0
			final_mono_ns:    mclk.monotonic_now_ns()
			schedule:         build_schedule(cfg, .step_budget_exhausted, -1, 0, out_choices)
		}
	}

	// Verify whether all remaining incomplete actors are genuinely blocked (deadlocked)
	// rather than a truncated non-terminal schedule.
	for a := 0; a < schedule.actor_count; a++ {
		if completed[a] {
			continue
		}
		res := step_fn(a, actor_steps[a], &mclk, user_data)
		if res.status != .blocked || res.advance_ns != 0 {
			return errors.new_literal(err_replay_divergence, .conflict, 'truncated non-terminal schedule')
		}
	}

	if schedule.terminal_status != .deadlocked || schedule.failed_actor != -1
		|| schedule.failure_code != 0 {
		return errors.new_literal(err_replay_divergence, .conflict, 'terminal verdict diverged from recorded schedule')
	}
	transfer_choices = true
	return ScheduleReport{
		status:           .deadlocked
		passed:           false
		seed:             schedule.seed
		steps_run:        schedule.choices.len
		actors_completed: actors_completed
		failed_actor:     -1
		failure_code:     0
		final_mono_ns:    mclk.monotonic_now_ns()
		schedule:         build_schedule(cfg, .deadlocked, -1, 0, out_choices)
	}
}

// explore_schedules runs num_schedules derived schedules and returns the first violation if any.
pub fn explore_schedules(cfg ScheduleConfig, num_schedules int, reset_fn ResetStateFn, step_fn ActorStepFn, inv_fn InvariantFn, user_data voidptr) !ExplorationReport {
	validate_schedule_cfg(cfg)!
	if num_schedules <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'num_schedules must be positive')
	}
	if step_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil step_fn')
	}

	mut budget_exhausted := 0
	for i := 0; i < num_schedules; i++ {
		cur_seed := cfg.seed.derive(u64(i))!
		if reset_fn != unsafe { nil } {
			reset_fn(cur_seed, user_data)!
		}
		sub_cfg := ScheduleConfig{
			seed:            cur_seed
			policy:          cfg.policy
			actor_count:     cfg.actor_count
			max_steps:       cfg.max_steps
			bug_depth:       cfg.bug_depth
			initial_wall:    cfg.initial_wall
			initial_mono_ns: cfg.initial_mono_ns
		}
		mut rep := run_schedule(sub_cfg, step_fn, inv_fn, user_data)!
		if rep.status == .completed {
			rep.destroy()
		} else if rep.status == .step_budget_exhausted {
			budget_exhausted++
			rep.destroy()
		} else {
			return ExplorationReport{
				status:           .found_violation
				schedules_run:    i + 1
				budget_exhausted: budget_exhausted
				passed:           false
				failing_index:    i
				failing_seed:     cur_seed
				failing_report:   rep
			}
		}
	}

	if budget_exhausted > 0 {
		return ExplorationReport{
			status:           .inconclusive_budget
			schedules_run:    num_schedules
			budget_exhausted: budget_exhausted
			passed:           false
			failing_index:    -1
		}
	}
	return ExplorationReport{
		status:           .completed_all
		schedules_run:    num_schedules
		budget_exhausted: 0
		passed:           true
		failing_index:    -1
	}
}
