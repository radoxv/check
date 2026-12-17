module concurrent

import base.clock
import base.context as bctx
import base.errors
import check
import kernels.random
import sync
import sync.stdatomic
import time

struct RegModel {}

fn reg_init(_ voidptr) int {
	return 0
}

// input: >0 means write(input), 0 means read()
fn reg_step(s int, inp int, _ voidptr) (int, int, bool) {
	if inp > 0 {
		return inp, inp, true
	}
	return s, s, true
}

fn reg_out_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn reg_hash_const_zero(_ int, _ voidptr) u64 {
	return 0
}

fn reg_state_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn reg_model_const_hash() Model[int, int, int] {
	return Model[int, int, int]{
		init_fn:    reg_init
		step_fn:    reg_step
		output_eq:  reg_out_eq
		state_hash: reg_hash_const_zero
		state_eq:   reg_state_eq
	}
}

fn test_history_zero_value_and_validation() {
	mut h := History[int, int]{}
	assert !h.is_valid()
	assert h.len() == 0
	assert h.cap() == 0
	h.reset()
	h.destroy()

	if _ := h.record_invoke(0, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	if _ := h.record_return(OpHandle{}, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	if _ := h.at(0) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}

	mut h2 := new_history[int, int](HistoryConfig{
		max_ops:        2
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h2.destroy()
	}

	if _ := h2.record_invoke(-1, 1) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_actor
		errors.destroy_error(err)
	}

	h2.add_operation(Operation[int, int]{
		actor_id:  0
		invoke_ts: 10
		return_ts: 5
		completed: true
		input:     1
		output:    1
	}) or {
		assert errors.code_of(err) == err_invalid_interval
		errors.destroy_error(err)
	}

	op0 := h2.record_invoke(0, 1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	h2.record_return(op0, 1) or {
		errors.destroy_error(err)
		assert false
	}
	// Double return must fail.
	h2.record_return(op0, 1) or {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}

	op1 := h2.record_invoke(1, 2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	h2.record_return(op1, 2) or {
		errors.destroy_error(err)
		assert false
	}

	// Full history must reject atomically.
	if _ := h2.record_invoke(0, 3) {
		assert false
	} else {
		assert errors.code_of(err) == err_history_full
		errors.destroy_error(err)
	}
	assert h2.len() == 2

	// Foreign handle must be rejected.
	mut other := new_history[int, int](HistoryConfig{
		max_ops:        2
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		other.destroy()
	}
	other_op := other.record_invoke(0, 9) or {
		errors.destroy_error(err)
		assert false
		return
	}
	h2.record_return(other_op, 9) or {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}

	// Stale handle after reset() must be rejected.
	other.reset()
	other.record_return(other_op, 9) or {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}
}

struct ReentrantClockState {
mut:
	hist History[int, int]
	ts   u64
}

fn reentrant_clock_now(ud voidptr) u64 {
	mut st := unsafe { &ReentrantClockState(ud) }
	_ = st.hist.len()
	st.ts += 10
	return st.ts
}

fn test_history_reentrant_clock_no_deadlock() {
	mut rcs := &ReentrantClockState{}
	defer {
		unsafe { free(rcs) }
	}
	clk := bctx.new_monotonic_source(reentrant_clock_now, voidptr(rcs), 1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut h := new_history[int, int](HistoryConfig{
		max_ops:        4
		clock:          clk
		timestamp_mode: .clock_ns
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h.destroy()
	}
	rcs.hist = h

	op := h.record_invoke(0, 42) or {
		errors.destroy_error(err)
		assert false
		return
	}
	h.record_return(op, 42) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert h.len() == 1
	rec := h.at(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rec.invoke_ts == 10
	assert rec.return_ts == 20
	assert rec.completed
}

fn test_linearizability_overlapping_writes_const_hash_and_memo() {
	mut h := new_history[int, int](HistoryConfig{
		max_ops:        8
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h.destroy()
	}
	// Op 0: write(1) [1, 4]
	// Op 1: write(2) [1, 4]
	// Op 2: read() -> 1 [5, 6]
	h.add_operation(Operation[int, int]{
		actor_id:  0
		invoke_ts: 1
		return_ts: 4
		completed: true
		input:     1
		output:    1
	}) or {
		errors.destroy_error(err)
		assert false
	}
	h.add_operation(Operation[int, int]{
		actor_id:  1
		invoke_ts: 1
		return_ts: 4
		completed: true
		input:     2
		output:    2
	}) or {
		errors.destroy_error(err)
		assert false
	}
	h.add_operation(Operation[int, int]{
		actor_id:  0
		invoke_ts: 5
		return_ts: 6
		completed: true
		input:     0
		output:    1
	}) or {
		errors.destroy_error(err)
		assert false
	}

	model := reg_model_const_hash()
	for mode := 0; mode < 2; mode++ {
		policy := if mode == 0 { MemoPolicy.disabled } else { MemoPolicy.exact_hash_and_eq }
		entries := if policy == .disabled { 0 } else { 16 }
		mut rep := check_linearizability[int, int, int](&h, model, CheckConfig{
			max_search_steps: 1000
			boundary_order:   .strict_before_only
			pending_policy:   .reject_incomplete
			memo_policy:      policy
			max_memo_entries: entries
		}) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert rep.status == .linearizable
		assert rep.linearizable
		assert rep.linearization_order.len == 3
		assert rep.linearization_order[0] == 1
		assert rep.linearization_order[1] == 0
		assert rep.linearization_order[2] == 2
		rep.destroy()
	}

	// Memo full (max_memo_entries = 1) must still be 100% sound.
	mut rep_full := check_linearizability[int, int, int](&h, model, CheckConfig{
		max_search_steps: 1000
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .exact_hash_and_eq
		max_memo_entries: 1
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_full.status == .linearizable
	assert rep_full.linearizable
	assert rep_full.linearization_order.len == 3
	assert rep_full.linearization_order[0] == 1
	assert rep_full.linearization_order[1] == 0
	assert rep_full.linearization_order[2] == 2
	rep_full.destroy()
}

fn test_linearizability_stale_read_and_budget_exhausted() {
	mut h := new_history[int, int](HistoryConfig{
		max_ops:        8
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h.destroy()
	}
	// Op 0: write(1) [1, 2]
	// Op 1: read() -> 0 [3, 4] (stale read)
	h.add_operation(Operation[int, int]{
		actor_id:  0
		invoke_ts: 1
		return_ts: 2
		completed: true
		input:     1
		output:    1
	}) or {
		errors.destroy_error(err)
		assert false
	}
	h.add_operation(Operation[int, int]{
		actor_id:  1
		invoke_ts: 3
		return_ts: 4
		completed: true
		input:     0
		output:    0
	}) or {
		errors.destroy_error(err)
		assert false
	}

	model := reg_model_const_hash()
	mut rep := check_linearizability[int, int, int](&h, model, CheckConfig{
		max_search_steps: 100
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
		max_memo_entries: 0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.status == .non_linearizable
	assert !rep.linearizable
	assert rep.counterexample.max_prefix_len == 1
	assert rep.counterexample.deepest_valid_prefix.len == 1
	assert rep.counterexample.deepest_valid_prefix[0] == 0
	assert rep.counterexample.blocking_op_ids.len == 1
	assert rep.counterexample.blocking_op_ids[0] == 1
	rep.destroy()

	// Budget exhaustion: 1 step is not enough for 2 operations.
	mut rep_b := check_linearizability[int, int, int](&h, model, CheckConfig{
		max_search_steps: 1
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
		max_memo_entries: 0
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_b.status == .budget_exhausted
	assert !rep_b.linearizable
	rep_b.destroy()
}

fn test_linearizability_boundary_order_and_pending_and_64_ops() {
	mut h := new_history[int, int](HistoryConfig{
		max_ops:        4
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h.destroy()
	}
	// Two zero-duration completed ops at [5, 5].
	h.add_operation(Operation[int, int]{
		actor_id:  0
		invoke_ts: 5
		return_ts: 5
		completed: true
		input:     1
		output:    1
	}) or {
		errors.destroy_error(err)
		assert false
	}
	h.add_operation(Operation[int, int]{
		actor_id:  1
		invoke_ts: 5
		return_ts: 5
		completed: true
		input:     2
		output:    2
	}) or {
		errors.destroy_error(err)
		assert false
	}

	model := reg_model_const_hash()
	mut rep_strict := check_linearizability[int, int, int](&h, model, CheckConfig{
		max_search_steps: 100
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_strict.linearizable
	rep_strict.destroy()

	mut rep_nonstrict := check_linearizability[int, int, int](&h, model, CheckConfig{
		max_search_steps: 100
		boundary_order:   .non_strict_before
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_nonstrict.status == .non_linearizable
	assert !rep_nonstrict.linearizable
	rep_nonstrict.destroy()

	// Pending operations under both policies.
	mut hp := new_history[int, int](HistoryConfig{
		max_ops:        4
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		hp.destroy()
	}
	_ = hp.record_invoke(0, 7) or {
		errors.destroy_error(err)
		assert false
		return
	}
	op_read := hp.record_invoke(1, 0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	hp.record_return(op_read, 7) or {
		errors.destroy_error(err)
		assert false
	}

	if _ := check_linearizability[int, int, int](&hp, model, CheckConfig{
		max_search_steps: 100
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_incomplete_operation
		errors.destroy_error(err)
	}

	mut rep_allow := check_linearizability[int, int, int](&hp, model, CheckConfig{
		max_search_steps: 100
		boundary_order:   .strict_before_only
		pending_policy:   .allow_omit_or_linearize
		memo_policy:      .disabled
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_allow.linearizable
	assert rep_allow.linearization_order.len == 2
	assert rep_allow.linearization_order[0] == 0
	assert rep_allow.linearization_order[1] == 1
	rep_allow.destroy()

	// Exact 64-op history succeeds, 65-op fails with err_limit_exceeded.
	mut h64 := new_history[int, int](HistoryConfig{
		max_ops:        65
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h64.destroy()
	}
	for i := 0; i < max_linearizability_ops; i++ {
		oh := h64.record_invoke(0, i + 1) or {
			errors.destroy_error(err)
			assert false
			return
		}
		h64.record_return(oh, i + 1) or {
			errors.destroy_error(err)
			assert false
		}
	}
	mut rep64 := check_linearizability[int, int, int](&h64, model, CheckConfig{
		max_search_steps: 1000
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep64.linearizable
	assert rep64.linearization_order.len == 64
	rep64.destroy()

	oh65 := h64.record_invoke(0, 65) or {
		errors.destroy_error(err)
		assert false
		return
	}
	h64.record_return(oh65, 65) or {
		errors.destroy_error(err)
		assert false
	}
	if _ := check_linearizability[int, int, int](&h64, model, CheckConfig{
		max_search_steps: 1000
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .disabled
	}) {
		assert false
	} else {
		assert errors.code_of(err) == err_limit_exceeded
		errors.destroy_error(err)
	}
}

struct PctBugState {
mut:
	phase int
	flag  bool
}

fn pct_reset(_ check.Seed, ud voidptr) ! {
	mut st := unsafe { &PctBugState(ud) }
	st.phase = 0
	st.flag = false
}

fn pct_step(actor_id int, actor_step int, _ &clock.ManualClock, ud voidptr) ActorStepResult {
	mut st := unsafe { &PctBugState(ud) }
	if actor_id == 0 {
		if actor_step == 0 {
			st.phase = 1
			return ActorStepResult{
				status:     .yielded
				advance_ns: 10
			}
		}
		st.phase = 2
		return ActorStepResult{
			status:     .completed
			advance_ns: 10
		}
	}
	// Actor 1: if it runs between actor 0's step 0 and step 1, triggers flag!
	if st.phase == 1 {
		st.flag = true
	}
	return ActorStepResult{
		status:     .completed
		advance_ns: 5
	}
}

fn pct_inv(_ int, _ &clock.ManualClock, ud voidptr) bool {
	st := unsafe { &PctBugState(ud) }
	return !st.flag
}

fn deadlock_step(_ int, _ int, _ &clock.ManualClock, _ voidptr) ActorStepResult {
	return ActorStepResult{
		status:     .blocked
		advance_ns: 0
	}
}

fn bad_blocked_step(_ int, _ int, _ &clock.ManualClock, _ voidptr) ActorStepResult {
	return ActorStepResult{
		status:     .blocked
		advance_ns: 1
	}
}

fn overflow_step(_ int, _ int, _ &clock.ManualClock, _ voidptr) ActorStepResult {
	return ActorStepResult{
		status:     .completed
		advance_ns: 2
	}
}

fn test_schedule_pct_replay_deadlock_and_clock_overflow() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(42, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut st := PctBugState{}
	mut exp := explore_schedules(ScheduleConfig{
		seed:            seed
		policy:          .pct_bug_depth
		actor_count:     2
		max_steps:       3
		bug_depth:       2
		initial_wall:    wall
		initial_mono_ns: 100
	}, 32, pct_reset, pct_step, pct_inv, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		exp.destroy()
	}
	assert exp.status == .found_violation
	assert !exp.passed
	assert exp.failing_report.status == .invariant_violated

	// Replay the failing schedule.
	pct_reset(seed, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
	}
	mut rep_replay := replay_schedule(&exp.failing_report.schedule, pct_step, pct_inv,
		voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_replay.status == .invariant_violated
	assert rep_replay.final_mono_ns == exp.failing_report.final_mono_ns
	rep_replay.destroy()

	// Truncated non-terminal schedule must fail with err_replay_divergence.
	mut trunc := Schedule{
		seed:            exp.failing_report.schedule.seed
		policy:          exp.failing_report.schedule.policy
		actor_count:     exp.failing_report.schedule.actor_count
		max_steps:       exp.failing_report.schedule.max_steps
		bug_depth:       exp.failing_report.schedule.bug_depth
		initial_wall:    exp.failing_report.schedule.initial_wall
		initial_mono_ns: exp.failing_report.schedule.initial_mono_ns
		terminal_status: exp.failing_report.schedule.terminal_status
		failed_actor:    exp.failing_report.schedule.failed_actor
		failure_code:    exp.failing_report.schedule.failure_code
		choices:         exp.failing_report.schedule.choices[..1].clone()
	}
	defer {
		trunc.destroy()
	}
	pct_reset(seed, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
	}
	if _ := replay_schedule(&trunc, pct_step, pct_inv, voidptr(&st)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// Deadlock detection + replay.
	mut dead := run_schedule(ScheduleConfig{
		seed:            seed
		policy:          .round_robin
		actor_count:     2
		max_steps:       4
		bug_depth:       0
		initial_wall:    wall
		initial_mono_ns: 100
	}, deadlock_step, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dead.destroy()
	}
	assert dead.status == .deadlocked
	mut dead_replay := replay_schedule(&dead.schedule, deadlock_step, unsafe { nil },
		unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert dead_replay.status == .deadlocked
	dead_replay.destroy()

	// Blocked with advance_ns != 0 must fail with err_invalid_operation.
	if _ := run_schedule(ScheduleConfig{
		seed:            seed
		policy:          .round_robin
		actor_count:     1
		max_steps:       2
		bug_depth:       0
		initial_wall:    wall
		initial_mono_ns: 0
	}, bad_blocked_step, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}

	// ManualClock overflow must fail with err_invalid_operation.
	if _ := run_schedule(ScheduleConfig{
		seed:            seed
		policy:          .round_robin
		actor_count:     1
		max_steps:       2
		bug_depth:       0
		initial_wall:    wall
		initial_mono_ns: max_u64 - 1
	}, overflow_step, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}
}

struct SharedMutexReg {
mut:
	mtx &sync.Mutex = unsafe { nil }
	val int
}

fn stress_reg_op(mut ctx bctx.Context, worker_id int, op_index int, mut rng random.Rng, mut hist History[int, int], ud voidptr) ! {
	ctx.check()!
	mut reg := unsafe { &SharedMutexReg(ud) }
	rv := rng.next_u64()!
	do_write := (rv & u64(1)) == 0
	if do_write {
		wval := worker_id * 100 + op_index + 1
		h := hist.record_invoke(worker_id, wval)!
		reg.mtx.lock()
		reg.val = wval
		reg.mtx.unlock()
		hist.record_return(h, wval)!
	} else {
		h := hist.record_invoke(worker_id, 0)!
		reg.mtx.lock()
		rval := reg.val
		reg.mtx.unlock()
		hist.record_return(h, rval)!
	}
}

fn stress_err_op(mut ctx bctx.Context, worker_id int, op_index int, mut rng random.Rng, mut hist History[int, int], ud voidptr) ! {
	if worker_id == 0 {
		return errors.new_literal(err_stress_failed, .conflict, 'intentional worker failure')
	}
	return stress_reg_op(mut ctx, worker_id, op_index, mut rng, mut hist, ud)
}

struct CancelHelper {
mut:
	cancel_h bctx.Cancel
}

fn cancel_after_delay(raw voidptr) {
	time.sleep(15 * time.millisecond)
	mut ch := unsafe { &CancelHelper(raw) }
	ch.cancel_h.cancel()
}

struct ParkedStressState {
mut:
	active_workers i64
	entered        i64
	gate_ready     &sync.Semaphore = unsafe { nil }
	cancel_h       bctx.Cancel
}

fn stress_parked_op(mut ctx bctx.Context, _ int, _ int, mut _ random.Rng, mut _ History[int, int], ud voidptr) ! {
	mut st := unsafe { &ParkedStressState(ud) }
	stdatomic.add_i64(&st.active_workers, 1)
	defer {
		stdatomic.add_i64(&st.active_workers, -1)
	}
	if stdatomic.add_i64(&st.entered, 1) == 1 && st.gate_ready != unsafe { nil } {
		st.gate_ready.post()
	}
	ctx.check()!
	time.sleep(50 * time.millisecond)
	ctx.check()!
}

fn cancel_when_worker_enters(raw voidptr) {
	mut st := unsafe { &ParkedStressState(raw) }
	st.gate_ready.wait()
	st.cancel_h.cancel()
}

fn test_run_stress_linearizable_cancel_and_error() {
	seed := check.seed_from_u64(77, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut reg := SharedMutexReg{
		mtx: sync.new_mutex()
	}
	defer {
		reg.mtx.destroy()
		unsafe { free(reg.mtx) }
	}
	mut root := bctx.background()
	mut hist := run_stress[int, int](mut root, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: 8
		max_callbacks:  16
		max_children:   16
	}, stress_reg_op, voidptr(&reg)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		hist.destroy()
	}
	assert hist.len() == 32

	mut rep := check_linearizability[int, int, int](&hist, reg_model_const_hash(), CheckConfig{
		max_search_steps: 50000
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .exact_hash_and_eq
		max_memo_entries: 4096
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep.destroy()
	}
	assert rep.status == .linearizable
	assert rep.linearizable

	// Worker error mid-stress must join cleanly and return error without leaks.
	if mut err_hist := run_stress[int, int](mut root, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: 4
		max_callbacks:  16
		max_children:   16
	}, stress_err_op, voidptr(&reg)) {
		err_hist.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_stress_failed
		errors.destroy_error(err)
	}

	// Parent cancellation mid-stress must unblock and join cleanly with active_workers == 0.
	mut cctx, ch := bctx.with_cancel(mut root, bctx.ContextOptions{
		max_callbacks: 16
		max_children:  16
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut pstate := &ParkedStressState{
		gate_ready: sync.new_semaphore()
		cancel_h:   ch
	}
	defer {
		pstate.cancel_h.close()
		pstate.gate_ready.destroy()
		unsafe { free(pstate.gate_ready) }
		unsafe { free(pstate) }
		cctx.destroy()
	}
	th := spawn cancel_when_worker_enters(voidptr(pstate))
	if mut chist := run_stress[int, int](mut cctx, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: 4
		max_callbacks:  16
		max_children:   16
	}, stress_parked_op, voidptr(pstate)) {
		chist.destroy()
		th.wait()
		assert false
	} else {
		th.wait()
		assert errors.code_of(err) == bctx.err_canceled
		errors.destroy_error(err)
	}
	assert stdatomic.load_i64(&pstate.active_workers) == 0

	// Pre-canceled context aborts start gate before any worker op_fn executes.
	mut cctx2, ch2 := bctx.with_cancel(mut root, bctx.ContextOptions{
		max_callbacks: 16
		max_children:  16
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ch2.cancel()
	mut pstate2 := &ParkedStressState{}
	defer {
		ch2.close()
		unsafe { free(pstate2) }
		cctx2.destroy()
	}
	if mut chist2 := run_stress[int, int](mut cctx2, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: 4
		max_callbacks:  16
		max_children:   16
	}, stress_parked_op, voidptr(pstate2)) {
		chist2.destroy()
		assert false
	} else {
		assert errors.code_of(err) == bctx.err_canceled
		errors.destroy_error(err)
	}
	assert stdatomic.load_i64(&pstate2.active_workers) == 0
	assert stdatomic.load_i64(&pstate2.entered) == 0
}

fn always_true_inv(_ int, _ &clock.ManualClock, _ voidptr) bool {
	return true
}

fn failing_actor_step_code(actor_id int, _ int, _ &clock.ManualClock, ud voidptr) ActorStepResult {
	code := unsafe { &int(ud) }
	if actor_id == 0 {
		return ActorStepResult{
			status:     .failed
			advance_ns: 1
			error_code: *code
		}
	}
	return ActorStepResult{
		status:     .completed
		advance_ns: 1
	}
}

fn test_replay_schedule_verdict_divergence() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(42, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// (a) .invariant_violated schedule replayed with true invariant -> err_replay_divergence.
	mut st := PctBugState{}
	mut exp := explore_schedules(ScheduleConfig{
		seed:            seed
		policy:          .pct_bug_depth
		actor_count:     2
		max_steps:       3
		bug_depth:       2
		initial_wall:    wall
		initial_mono_ns: 100
	}, 32, pct_reset, pct_step, pct_inv, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		exp.destroy()
	}
	assert exp.status == .found_violation
	assert exp.failing_report.schedule.terminal_status == .invariant_violated
	pct_reset(seed, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
	}
	if mut bad_rep := replay_schedule(&exp.failing_report.schedule, pct_step, always_true_inv,
		voidptr(&st)) {
		bad_rep.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// (b) .actor_failed schedule replayed with changed error_code -> err_replay_divergence.
	mut err_code := 7001
	mut fail_rep := run_schedule(ScheduleConfig{
		seed:            seed
		policy:          .round_robin
		actor_count:     2
		max_steps:       4
		bug_depth:       0
		initial_wall:    wall
		initial_mono_ns: 100
	}, failing_actor_step_code, unsafe { nil }, voidptr(&err_code)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fail_rep.destroy()
	}
	assert fail_rep.status == .actor_failed
	assert fail_rep.schedule.terminal_status == .actor_failed
	assert fail_rep.schedule.failed_actor == 0
	assert fail_rep.schedule.failure_code == 7001

	err_code = 7002
	if mut bad_fail := replay_schedule(&fail_rep.schedule, failing_actor_step_code,
		unsafe { nil }, voidptr(&err_code)) {
		bad_fail.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// (c) unset terminal_status must fail closed with err_invalid_config.
	mut unset_sched := Schedule{
		seed:            fail_rep.schedule.seed
		policy:          fail_rep.schedule.policy
		actor_count:     fail_rep.schedule.actor_count
		max_steps:       fail_rep.schedule.max_steps
		bug_depth:       fail_rep.schedule.bug_depth
		initial_wall:    fail_rep.schedule.initial_wall
		initial_mono_ns: fail_rep.schedule.initial_mono_ns
		choices:         fail_rep.schedule.choices.clone()
	}
	defer {
		unset_sched.destroy()
	}
	if mut bad_unset := replay_schedule(&unset_sched, failing_actor_step_code, unsafe { nil },
		voidptr(&err_code)) {
		bad_unset.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
}

struct SharedExhaustiveData {
	alphabet []u8
	payload  []u8
mut:
	failures i64
}

fn tsan_seq_cb(seq []u8, _ voidptr) check.Verdict {
	if seq.len == 3 && seq[0] == u8(`b`) && seq[1] == u8(`a`) && seq[2] == u8(`c`) {
		return check.verdict_fail(901)
	}
	return check.verdict_pass()
}

fn tsan_pair_cb(a []u8, b []u8, _ voidptr) check.Verdict {
	if a.len == 1 && b.len == 1 && a[0] == u8(`c`) && b[0] == u8(`a`) {
		return check.verdict_fail(902)
	}
	return check.verdict_pass()
}

fn tsan_chunk_cb(input []u8, cuts []int, _ voidptr) check.Verdict {
	// Verify checksum across all chunks via index reads (zero shared array-flag mutation).
	mut sum := u64(0)
	mut start := 0
	for c in cuts {
		for i := start; i < c; i++ {
			sum += u64(input[i])
		}
		start = c
	}
	for i := start; i < input.len; i++ {
		sum += u64(input[i])
	}
	if sum == 0 && input.len > 0 {
		return check.verdict_fail(999)
	}
	if cuts.len == 2 && cuts[0] == 2 && cuts[1] == 4 {
		return check.verdict_fail(903)
	}
	return check.verdict_pass()
}

fn tsan_chunk_slice_cb(input []u8, cuts []int, _ voidptr) check.Verdict {
	// Exercise real V slice creation on a thread-local input copy under TSan.
	mut total := 0
	mut start := 0
	for c in cuts {
		part := input[start..c]
		total += part.len
		start = c
	}
	tail := input[start..]
	total += tail.len
	if total != input.len {
		return check.verdict_fail(998)
	}
	return check.verdict_pass()
}

fn tsan_exhaustive_worker(ud voidptr) {
	mut shared_data := unsafe { &SharedExhaustiveData(ud) }
	for _ in 0 .. 4 {
		mut srep := check.run_exhaustive_seq[u8](check.ExhaustiveSeqConfig{
			min_len:       0
			max_len:       4
			max_cases:     256
			budget_policy: .require_complete
		}, shared_data.alphabet, tsan_seq_cb, unsafe { nil }) or {
			errors.destroy_error(err)
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}
		s_ok := srep.status == .falsified && srep.failure_code == 901
			&& srep.counterexample.len == 3 && srep.counterexample[0] == u8(`b`)
		srep.destroy()
		if !s_ok {
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}

		mut prep := check.run_exhaustive_pairs[u8](check.ExhaustivePairConfig{
			min_len_a:     0
			max_len_a:     2
			min_len_b:     0
			max_len_b:     2
			max_cases:     256
			budget_policy: .require_complete
			order:         .by_total_len
		}, shared_data.alphabet, tsan_pair_cb, unsafe { nil }) or {
			errors.destroy_error(err)
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}
		p_ok := prep.status == .falsified && prep.failure_code == 902
			&& prep.counterexample_a.len == 1 && prep.counterexample_b.len == 1
		prep.destroy()
		if !p_ok {
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}

		mut crep := check.run_exhaustive_chunk_splits[u8](check.ExhaustiveChunkSplitConfig{
			min_cuts:      0
			max_cuts:      2
			max_cases:     64
			budget_policy: .require_complete
			split_policy:  .non_empty_chunks
		}, shared_data.payload, tsan_chunk_cb, unsafe { nil }) or {
			errors.destroy_error(err)
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}
		c_ok := crep.status == .falsified && crep.failure_code == 903
			&& crep.failing_cuts.len == 2 && crep.failing_cuts[0] == 2
			&& crep.failing_cuts[1] == 4
		crep.destroy()
		if !c_ok {
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}

		// Also verify real sub-slicing on a thread-local copy of payload under TSan.
		mut local_payload := []u8{len: shared_data.payload.len}
		for i := 0; i < shared_data.payload.len; i++ {
			local_payload[i] = shared_data.payload[i]
		}
		mut s_crep := check.run_exhaustive_chunk_splits[u8](check.ExhaustiveChunkSplitConfig{
			min_cuts:      0
			max_cuts:      2
			max_cases:     64
			budget_policy: .require_complete
			split_policy:  .non_empty_chunks
		}, local_payload, tsan_chunk_slice_cb, unsafe { nil }) or {
			unsafe { local_payload.free() }
			errors.destroy_error(err)
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}
		unsafe { local_payload.free() }
		sc_ok := s_crep.passed && s_crep.cases_run == 16
		s_crep.destroy()
		if !sc_ok {
			stdatomic.add_i64(&shared_data.failures, 1)
			return
		}
	}
}

fn test_exhaustive_combinators_concurrent_tsan() {
	mut shared_data := &SharedExhaustiveData{
		alphabet: [u8(`a`), u8(`b`), u8(`c`)]
		payload:  [u8(`0`), u8(`1`), u8(`2`), u8(`3`), u8(`4`), u8(`5`)]
	}
	defer {
		unsafe {
			shared_data.alphabet.free()
			shared_data.payload.free()
			free(shared_data)
		}
	}
	t0 := spawn tsan_exhaustive_worker(voidptr(shared_data))
	t1 := spawn tsan_exhaustive_worker(voidptr(shared_data))
	t2 := spawn tsan_exhaustive_worker(voidptr(shared_data))
	t3 := spawn tsan_exhaustive_worker(voidptr(shared_data))
	t0.wait()
	t1.wait()
	t2.wait()
	t3.wait()
	assert stdatomic.load_i64(&shared_data.failures) == 0
}

struct BlockedPriorityZeroState {
mut:
	phase       int
	actor1_done bool
	bug         bool
}

fn bpz_reset(_ check.Seed, ud voidptr) ! {
	mut st := unsafe { &BlockedPriorityZeroState(ud) }
	st.phase = 0
	st.actor1_done = false
	st.bug = false
}

fn bpz_step(actor_id int, actor_step int, _ &clock.ManualClock, ud voidptr) ActorStepResult {
	mut st := unsafe { &BlockedPriorityZeroState(ud) }
	if actor_id == 0 {
		if !st.actor1_done {
			return ActorStepResult{
				status:     .blocked
				advance_ns: 0
			}
		}
		return ActorStepResult{
			status:     .completed
			advance_ns: 1
		}
	}
	if actor_id == 1 {
		if actor_step == 0 {
			st.phase = 1
			return ActorStepResult{
				status:     .yielded
				advance_ns: 1
			}
		}
		if actor_step == 1 {
			st.phase = 2
			return ActorStepResult{
				status:     .yielded
				advance_ns: 1
			}
		}
		st.phase = 3
		st.actor1_done = true
		return ActorStepResult{
			status:     .completed
			advance_ns: 1
		}
	}
	if st.phase == 2 {
		st.bug = true
	}
	return ActorStepResult{
		status:     .completed
		advance_ns: 1
	}
}

fn bpz_inv(_ int, _ &clock.ManualClock, ud voidptr) bool {
	st := unsafe { &BlockedPriorityZeroState(ud) }
	return !st.bug
}

fn test_pct_demotes_runnable_actor_past_blocked_priority_zero() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(123, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut st := BlockedPriorityZeroState{}
	mut rr_rep := run_schedule(ScheduleConfig{
		seed:            seed
		policy:          .round_robin
		actor_count:     3
		max_steps:       6
		bug_depth:       0
		initial_wall:    wall
		initial_mono_ns: 0
	}, bpz_step, bpz_inv, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rr_rep.destroy()
	}
	assert rr_rep.status == .completed
	assert rr_rep.passed

	mut exp := explore_schedules(ScheduleConfig{
		seed:            seed
		policy:          .pct_bug_depth
		actor_count:     3
		max_steps:       5
		bug_depth:       2
		initial_wall:    wall
		initial_mono_ns: 0
	}, 64, bpz_reset, bpz_step, bpz_inv, voidptr(&st)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		exp.destroy()
	}
	assert exp.status == .found_violation
	assert !exp.passed
	assert exp.failing_report.status == .invariant_violated
}

fn stress_must_not_run(mut _ bctx.Context, _ int, _ int, mut _ random.Rng, mut _ History[int, int], ud voidptr) ! {
	mut ran := unsafe { &i64(ud) }
	stdatomic.add_i64(ran, 1)
}

fn test_run_stress_checked_mul_overflow_rejects_before_workers() {
	seed := check.seed_from_u64(55, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut root := bctx.background()
	mut ran := i64(0)
	overflow_ops := int((u64(1) << 62) + 1)
	if mut h := run_stress[int, int](mut root, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: overflow_ops
		max_callbacks:  8
		max_children:   8
	}, stress_must_not_run, voidptr(&ran)) {
		h.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_config
		errors.destroy_error(err)
	}
	assert stdatomic.load_i64(&ran) == 0
}

// --- AC-74 DPOR unit tests & TSan concurrent safety ---

struct DporUnitModel {
mut:
	calls        int
	flip_on_call int
	x            int
	lock_a       int
	lock_b       int
}

fn dpor_unit_reset(_ check.Seed, ud voidptr) ! {
	mut m := unsafe { &DporUnitModel(ud) }
	m.x = 0
	m.lock_a = -1
	m.lock_b = -1
}

fn dpor_probe_unset(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporProbeResult {
	return DporProbeResult{}
}

fn dpor_probe_bad_blocked_local(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporProbeResult {
	return DporProbeResult{
		availability: .blocked
		block_effect: .local_pure
	}
}

fn dpor_step_unset_effect(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporStepResult {
	return DporStepResult{
		status: .completed
	}
}

fn dpor_step_nondet(actor_id int, _ int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &DporUnitModel(ud) }
	m.calls++
	if m.calls == m.flip_on_call {
		return dpor_step_access(.completed, 999, .write)
	}
	m.x = actor_id + 1
	return dpor_step_access(.completed, 1, .write)
}

fn dpor_abba_probe(actor_id int, actor_step int, _ &clock.ManualClock, ud voidptr) DporProbeResult {
	m := unsafe { &DporUnitModel(ud) }
	if actor_id == 0 {
		if actor_step == 0 {
			return if m.lock_a == -1 { dpor_enabled() } else { dpor_blocked_access(1, .write) }
		}
		if actor_step == 1 {
			return if m.lock_b == -1 { dpor_enabled() } else { dpor_blocked_access(2, .write) }
		}
		return dpor_enabled()
	}
	if actor_step == 0 {
		return if m.lock_b == -1 { dpor_enabled() } else { dpor_blocked_access(2, .write) }
	}
	if actor_step == 1 {
		return if m.lock_a == -1 { dpor_enabled() } else { dpor_blocked_access(1, .write) }
	}
	return dpor_enabled()
}

fn dpor_abba_step(actor_id int, actor_step int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &DporUnitModel(ud) }
	if actor_id == 0 {
		if actor_step == 0 {
			m.lock_a = 0
			return dpor_step_access(.yielded, 1, .write)
		}
		if actor_step == 1 {
			m.lock_b = 0
			m.x = m.x * 10 + 1
			return dpor_step_access(.yielded, 2, .write)
		}
		m.lock_b = -1
		m.lock_a = -1
		return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .write },
			ResourceAccess{ resource_id: 2, kind: .write })
	}
	if actor_step == 0 {
		m.lock_b = 1
		return dpor_step_access(.yielded, 2, .write)
	}
	if actor_step == 1 {
		m.lock_a = 1
		m.x = m.x * 10 + 2
		return dpor_step_access(.yielded, 1, .write)
	}
	m.lock_a = -1
	m.lock_b = -1
	return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .write },
		ResourceAccess{ resource_id: 2, kind: .write })
}

fn dpor_step_yield_forever(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporStepResult {
	return dpor_step_local(.yielded, 0, 0)
}

fn test_dpor_config_validation_and_fail_closed() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(42, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	bad_cfgs := [
		DporConfig{
			seed:          check.Seed{}
			actor_count:   2
			max_steps:     8
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   0
			max_steps:     8
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   max_dpor_actors + 1
			max_steps:     8
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   2
			max_steps:     0
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   2
			max_steps:     max_dpor_steps + 1
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   2
			max_steps:     8
			max_schedules: 0
			reduction:     .dpor_sleep_sets
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   2
			max_steps:     8
			max_schedules: 16
			reduction:     .unset
			stop_policy:   .explore_all
			initial_wall:  wall
		},
		DporConfig{
			seed:          seed
			actor_count:   2
			max_steps:     8
			max_schedules: 16
			reduction:     .dpor_sleep_sets
			stop_policy:   .unset
			initial_wall:  wall
		},
	]!
	for bcfg in bad_cfgs {
		if _ := bcfg.validate() {
			assert false
		} else {
			assert errors.code_of(err) == err_invalid_config
			errors.destroy_error(err)
		}
	}

	ok_cfg := DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       8
		max_schedules:   64
		reduction:       .dpor_sleep_sets
		stop_policy:     .stop_on_first_violation
		initial_wall:    wall
		initial_mono_ns: 100
	}
	mut model := DporUnitModel{}
	// Nil callback fails closed with err_invalid_spec.
	if mut r := explore_dpor(ok_cfg, unsafe { nil }, dpor_always_enabled, dpor_abba_step,
		unsafe { nil }, unsafe { nil }, voidptr(&model)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_spec
		errors.destroy_error(err)
	}
	// Unset probe / blocked local_pure / unset StepEffect fail closed with err_invalid_operation.
	if mut r := explore_dpor(ok_cfg, dpor_unit_reset, dpor_probe_unset, dpor_abba_step,
		unsafe { nil }, unsafe { nil }, voidptr(&model)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}
	if mut r := explore_dpor(ok_cfg, dpor_unit_reset, dpor_probe_bad_blocked_local, dpor_abba_step,
		unsafe { nil }, unsafe { nil }, voidptr(&model)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}
	if mut r := explore_dpor(ok_cfg, dpor_unit_reset, dpor_always_enabled, dpor_step_unset_effect,
		unsafe { nil }, unsafe { nil }, voidptr(&model)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_invalid_operation
		errors.destroy_error(err)
	}

	// Non-deterministic step_fn triggers err_replay_divergence during prefix replay.
	mut nd := DporUnitModel{
		flip_on_call: 3
	}
	if mut r := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 100
	}, dpor_unit_reset, dpor_always_enabled, dpor_step_nondet, unsafe { nil }, unsafe { nil },
		voidptr(&nd)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// Honest inconclusive_budget on max_steps truncation.
	mut trunc := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       3
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 100
	}, dpor_unit_reset, dpor_always_enabled, dpor_step_yield_forever, unsafe { nil },
		unsafe { nil }, voidptr(&model)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert trunc.status == .inconclusive_budget && !trunc.passed && trunc.budget_exhausted
	assert trunc.step_budget_exhausted > 0
	trunc.destroy()
	trunc.destroy()

	// AB-BA deadlock captured and deterministically replayed via replay_dpor_trace;
	// tampering trace fails closed with err_replay_divergence.
	mut abba_rep := explore_dpor(ok_cfg, dpor_unit_reset, dpor_abba_probe, dpor_abba_step,
		unsafe { nil }, unsafe { nil }, voidptr(&model)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		abba_rep.destroy()
	}
	assert abba_rep.status == .found_violation && !abba_rep.passed
	assert abba_rep.deadlocks_found == 1 && abba_rep.has_failing_trace
	assert abba_rep.failing_trace.terminal_status == .deadlocked
	rr := replay_dpor_trace(&abba_rep.failing_trace, dpor_unit_reset, dpor_abba_probe,
		dpor_abba_step, unsafe { nil }, voidptr(&model)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rr.status == .deadlocked && !rr.passed && rr.steps_run == abba_rep.failing_trace.choices.len

	// Nil trace fails closed with err_uninitialized.
	if _ := replay_dpor_trace(unsafe { nil }, dpor_unit_reset, dpor_abba_probe, dpor_abba_step,
		unsafe { nil }, voidptr(&model)) {
		assert false
	} else {
		assert errors.code_of(err) == err_uninitialized
		errors.destroy_error(err)
	}
	// Truncated non-terminal trace fails closed with err_replay_divergence.
	mut bad_trace := DporTrace{
		seed:            abba_rep.failing_trace.seed
		actor_count:     2
		max_steps:       8
		initial_wall:    wall
		initial_mono_ns: 100
		terminal_status: .deadlocked
		failed_actor:    -1
		failure_code:    0
		final_mono_ns:   100
		choices:         []ScheduleChoice{}
	}
	if _ := replay_dpor_trace(&bad_trace, dpor_unit_reset, dpor_abba_probe, dpor_abba_step,
		unsafe { nil }, voidptr(&model)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}
}

struct TsanAc72Ac74Shared {
	wall clock.Timestamp
mut:
	failures i64
}

fn tsan_ddmin_cb(cand []u8, _ voidptr) check.Verdict {
	mut stage := 0
	for b in cand {
		if stage == 0 && b == u8(`A`) {
			stage = 1
		} else if stage == 1 && b == u8(`B`) {
			return check.verdict_fail(721)
		}
	}
	return check.verdict_pass()
}

fn tsan_ac72_ac74_worker(ud voidptr) {
	mut sh := unsafe { &TsanAc72Ac74Shared(ud) }
	seed := check.seed_from_u64(99, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		stdatomic.add_i64(&sh.failures, 1)
		return
	}
	mut inp := []u8{len: 64, init: u8(`.`)}
	inp[10] = u8(`A`)
	inp[52] = u8(`B`)
	defer {
		unsafe { inp.free() }
	}
	mut dr := check.ddmin_bytes(inp, check.DdminConfig{
		max_evals:         256
		max_steps:         128
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 64
		max_cache_bytes:   8192
	}, tsan_ddmin_cb, unsafe { nil }) or {
		errors.destroy_error(err)
		stdatomic.add_i64(&sh.failures, 1)
		return
	}
	d_ok := dr.status == .minimized_one_minimal && dr.minimized_len == 2 && dr.witness[0] == u8(`A`)
		&& dr.witness[1] == u8(`B`)
	dr.destroy()
	if !d_ok {
		stdatomic.add_i64(&sh.failures, 1)
		return
	}

	mut model := DporUnitModel{}
	mut rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       8
		max_schedules:   32
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    sh.wall
		initial_mono_ns: 0
	}, dpor_unit_reset, dpor_abba_probe, dpor_abba_step, unsafe { nil }, unsafe { nil },
		voidptr(&model)) or {
		errors.destroy_error(err)
		stdatomic.add_i64(&sh.failures, 1)
		return
	}
	ok_dpor := rep.status == .found_violation && rep.deadlocks_found == 1 && rep.schedules_run == 3
	if ok_dpor && rep.has_failing_trace {
		if rr := replay_dpor_trace(&rep.failing_trace, dpor_unit_reset, dpor_abba_probe,
			dpor_abba_step, unsafe { nil }, voidptr(&model)) {
			if rr.status != .deadlocked {
				stdatomic.add_i64(&sh.failures, 1)
			}
		} else {
			errors.destroy_error(err)
			stdatomic.add_i64(&sh.failures, 1)
		}
	} else {
		stdatomic.add_i64(&sh.failures, 1)
	}
	rep.destroy()
}

fn test_dpor_and_ddmin_concurrent_tsan_safe() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut sh := &TsanAc72Ac74Shared{
		wall: wall
	}
	defer {
		unsafe { free(sh) }
	}
	mut threads := []thread{cap: 4}
	defer {
		unsafe { threads.free() }
	}
	for _ in 0 .. 4 {
		threads << spawn tsan_ac72_ac74_worker(voidptr(sh))
	}
	for t in threads {
		t.wait()
	}
	assert stdatomic.load_i64(&sh.failures) == 0
}

struct DporEdgeModel {
mut:
	resets    int
	inv_calls int
	x         int
	inv_fail  bool
	drift_en  bool
	drift_inv bool
}

fn dpor_edge_reset(_ check.Seed, ud voidptr) ! {
	mut m := unsafe { &DporEdgeModel(ud) }
	m.resets++
	m.x = 0
}

fn dpor_yield_then_block_probe(_ int, actor_step int, _ &clock.ManualClock, _ voidptr) DporProbeResult {
	if actor_step == 0 {
		return dpor_enabled()
	}
	return dpor_blocked_opaque()
}

fn dpor_yield_then_block_step(_ int, _ int, _ &clock.ManualClock, _ voidptr) DporStepResult {
	return dpor_step_local(.yielded, 5, 0)
}

fn dpor_fail_and_inv_step(actor_id int, _ int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &DporEdgeModel(ud) }
	if actor_id == 0 {
		if m.inv_fail {
			m.x = 42
			return dpor_step_access(.completed, 1, .write)
		}
		return DporStepResult{
			status:     .failed
			advance_ns: 7
			error_code: 909
			effect:     .local_pure
		}
	}
	m.x = 1
	return dpor_step_access(.completed, 1, .write)
}

fn dpor_fail_and_inv_check(_ int, _ &clock.ManualClock, ud voidptr) bool {
	m := unsafe { &DporEdgeModel(ud) }
	return m.x != 42
}

fn dpor_opaque_vs_local_step(actor_id int, _ int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &DporEdgeModel(ud) }
	m.x = m.x * 10 + (actor_id + 1)
	if actor_id == 0 {
		return dpor_step_access(.completed, 7, .opaque)
	}
	return dpor_step_local(.completed, 0, 0)
}

fn dpor_drift_probe(actor_id int, _ int, _ &clock.ManualClock, ud voidptr) DporProbeResult {
	m := unsafe { &DporEdgeModel(ud) }
	if m.drift_en && m.resets >= 2 && actor_id == 1 {
		return dpor_blocked_opaque()
	}
	return dpor_enabled()
}

fn dpor_drift_step(actor_id int, step int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &DporEdgeModel(ud) }
	m.x = m.x * 10 + (actor_id + 1)
	st := if step >= 1 { ActorStepStatus.completed } else { ActorStepStatus.yielded }
	return dpor_step_access(st, 1, .write)
}

fn dpor_drift_inv(_ int, _ &clock.ManualClock, ud voidptr) bool {
	mut m := unsafe { &DporEdgeModel(ud) }
	m.inv_calls++
	if m.drift_inv && m.resets >= 2 {
		return false
	}
	return true
}

fn test_dpor_deadlock_at_max_steps_replay_and_tampering_and_failure_paths() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(303, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut em := DporEdgeModel{}

	// 1. Deadlock at exact choices.len == max_steps must replay cleanly and reject forged step_budget_exhausted.
	mut dl_rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     1
		max_steps:       1
		max_schedules:   8
		reduction:       .dpor_sleep_sets
		stop_policy:     .stop_on_first_violation
		initial_wall:    wall
		initial_mono_ns: 100
	}, dpor_edge_reset, dpor_yield_then_block_probe, dpor_yield_then_block_step, unsafe { nil },
		unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		dl_rep.destroy()
	}
	assert dl_rep.status == .found_violation && dl_rep.deadlocks_found == 1
	assert dl_rep.failing_trace.choices.len == 1
	assert dl_rep.failing_trace.terminal_status == .deadlocked
	dl_rr := replay_dpor_trace(&dl_rep.failing_trace, dpor_edge_reset,
		dpor_yield_then_block_probe, dpor_yield_then_block_step, unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert dl_rr.status == .deadlocked && dl_rr.steps_run == 1 && dl_rr.final_mono_ns == 105

	mut forged := DporTrace{
		seed:            dl_rep.failing_trace.seed
		actor_count:     1
		max_steps:       1
		initial_wall:    wall
		initial_mono_ns: 100
		terminal_status: .step_budget_exhausted
		failed_actor:    -1
		failure_code:    0
		final_mono_ns:   105
		choices:         dl_rep.failing_trace.choices.clone()
	}
	defer {
		forged.destroy()
	}
	if _ := replay_dpor_trace(&forged, dpor_edge_reset, dpor_yield_then_block_probe,
		dpor_yield_then_block_step, unsafe { nil }, voidptr(&em)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// 2. Actor .failed path + replay + tampered failure_code/outcome/virtual_ns rejection.
	em.inv_fail = false
	mut fail_rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .stop_on_first_violation
		initial_wall:    wall
		initial_mono_ns: 10
	}, dpor_edge_reset, dpor_always_enabled, dpor_fail_and_inv_step, unsafe { nil },
		unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fail_rep.destroy()
	}
	assert fail_rep.status == .found_violation && fail_rep.violations_found == 1
	assert fail_rep.failing_trace.terminal_status == .actor_failed
	assert fail_rep.failing_trace.failed_actor == 0 && fail_rep.failing_trace.failure_code == 909
	fr := replay_dpor_trace(&fail_rep.failing_trace, dpor_edge_reset, dpor_always_enabled,
		dpor_fail_and_inv_step, unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert fr.status == .actor_failed && fr.failure_code == 909 && fr.final_mono_ns == 17

	// Tamper failure_code
	mut bad_code := DporTrace{
		seed:            fail_rep.failing_trace.seed
		actor_count:     2
		max_steps:       4
		initial_wall:    wall
		initial_mono_ns: 10
		terminal_status: .actor_failed
		failed_actor:    0
		failure_code:    910
		final_mono_ns:   17
		choices:         fail_rep.failing_trace.choices.clone()
	}
	defer {
		bad_code.destroy()
	}
	if _ := replay_dpor_trace(&bad_code, dpor_edge_reset, dpor_always_enabled,
		dpor_fail_and_inv_step, unsafe { nil }, voidptr(&em)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}
	// Tamper virtual_ns on choice 0
	mut bad_vns := DporTrace{
		seed:            fail_rep.failing_trace.seed
		actor_count:     2
		max_steps:       4
		initial_wall:    wall
		initial_mono_ns: 10
		terminal_status: .actor_failed
		failed_actor:    0
		failure_code:    909
		final_mono_ns:   17
		choices:         fail_rep.failing_trace.choices.clone()
	}
	defer {
		bad_vns.destroy()
	}
	bad_vns.choices[0] = ScheduleChoice{
		step:       0
		actor_id:   0
		outcome:    .failed
		advance_ns: 7
		virtual_ns: 999
	}
	if _ := replay_dpor_trace(&bad_vns, dpor_edge_reset, dpor_always_enabled,
		dpor_fail_and_inv_step, unsafe { nil }, voidptr(&em)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}
	// Tamper outcome on choice 0
	mut bad_out := DporTrace{
		seed:            fail_rep.failing_trace.seed
		actor_count:     2
		max_steps:       4
		initial_wall:    wall
		initial_mono_ns: 10
		terminal_status: .actor_failed
		failed_actor:    0
		failure_code:    909
		final_mono_ns:   17
		choices:         fail_rep.failing_trace.choices.clone()
	}
	defer {
		bad_out.destroy()
	}
	bad_out.choices[0] = ScheduleChoice{
		step:       0
		actor_id:   0
		outcome:    .completed
		advance_ns: 7
		virtual_ns: 17
	}
	if _ := replay_dpor_trace(&bad_out, dpor_edge_reset, dpor_always_enabled,
		dpor_fail_and_inv_step, unsafe { nil }, voidptr(&em)) {
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// 3. Invariant violation path under .stop_on_first_violation + replay.
	em.inv_fail = true
	mut inv_rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .stop_on_first_violation
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_always_enabled, dpor_fail_and_inv_step, dpor_fail_and_inv_check,
		unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		inv_rep.destroy()
	}
	assert inv_rep.status == .found_violation
	assert inv_rep.failing_trace.terminal_status == .invariant_violated
	ir := replay_dpor_trace(&inv_rep.failing_trace, dpor_edge_reset, dpor_always_enabled,
		dpor_fail_and_inv_step, dpor_fail_and_inv_check, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ir.status == .invariant_violated && !ir.passed

	// 4. AccessKind.opaque inside resource_list MUST conflict with .local_pure (explores both orders).
	mut op_rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_always_enabled, dpor_opaque_vs_local_step, unsafe { nil },
		unsafe { nil }, voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		op_rep.destroy()
	}
	assert op_rep.passed && op_rep.schedules_run == 2

	// 5. Reset-dependent probe divergence on initialized frame triggers err_replay_divergence.
	mut dm1 := DporEdgeModel{
		drift_en: true
	}
	if mut r := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_drift_probe, dpor_drift_step, unsafe { nil }, unsafe { nil },
		voidptr(&dm1)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}

	// 6. Prefix invariant divergence during replay triggers err_replay_divergence.
	mut dm2 := DporEdgeModel{
		drift_inv: true
	}
	if mut r := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     2
		max_steps:       4
		max_schedules:   16
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_always_enabled, dpor_drift_step, dpor_drift_inv, unsafe { nil },
		voidptr(&dm2)) {
		r.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_replay_divergence
		errors.destroy_error(err)
	}
}

fn dpor_sleep_prune_step(actor_id int, actor_step int, _ &clock.ManualClock, _ voidptr) DporStepResult {
	// 100% sound 4-actor model with accurately declared unconditional accesses triggering sleep-set pruning:
	// A0: W(1); A1: R(1) -> W(2); A2: R(1) -> W(2); A3: W(2).
	match actor_id {
		0 {
			return dpor_step_access(.completed, 1, .write)
		}
		1, 2 {
			if actor_step == 0 {
				return dpor_step_access(.yielded, 1, .read)
			}
			return dpor_step_access(.completed, 2, .write)
		}
		else {
			return dpor_step_access(.completed, 2, .write)
		}
	}
}

fn test_dpor_max_schedules_near_max_int_no_sleep_cap_overflow() {
	// Width-independent direct boundary checks for saturating u64 helpers.
	assert dpor_sat_mul_u64(0, max_u64) == 0
	assert dpor_sat_mul_u64(max_u64, 0) == 0
	assert dpor_sat_mul_u64(max_u64, 1) == max_u64
	assert dpor_sat_mul_u64(max_u64, 2) == max_u64
	assert dpor_sat_mul_u64(u64(1) << 32, u64(1) << 32) == max_u64
	assert dpor_sat_mul_u64(u64(1) << 32, (u64(1) << 32) - 1) == max_u64 - (u64(1) << 32) + 1
	assert dpor_sat_add_u64(max_u64 - 64, 64) == max_u64
	assert dpor_sat_add_u64(max_u64 - 63, 64) == max_u64
	assert dpor_sat_add_u64(max_u64, 1) == max_u64
	assert dpor_sat_add_u64(100, 64) == 164

	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(404, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut em := DporEdgeModel{}
	mut ref_rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     4
		max_steps:       16
		max_schedules:   1024
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_always_enabled, dpor_sleep_prune_step, unsafe { nil }, unsafe { nil },
		voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		ref_rep.destroy()
	}
	assert ref_rep.status == .completed_all && ref_rep.passed && !ref_rep.budget_exhausted
	assert ref_rep.sleep_pruned > 0

	// u64(max_int) * u64(4) * u64(16) + u64(64) wraps modulo 2^64 to 0 without saturating arithmetic.
	mut rep := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     4
		max_steps:       16
		max_schedules:   max_int
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, dpor_edge_reset, dpor_always_enabled, dpor_sleep_prune_step, unsafe { nil }, unsafe { nil },
		voidptr(&em)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep.destroy()
	}
	assert rep.status == .completed_all
	assert rep.passed
	assert !rep.budget_exhausted
	assert rep.schedules_run == ref_rep.schedules_run
	assert rep.sleep_pruned == ref_rep.sleep_pruned
}

fn stress_worker_returns_canceled_err(mut _ bctx.Context, _ int, _ int, mut _ random.Rng, mut _ History[int, int], _ voidptr) ! {
	return errors.new_literal(12345, .canceled, 'worker returned canceled error')
}

fn test_run_stress_worker_canceled_error_fails_closed() {
	seed := check.seed_from_u64(505, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut bg := bctx.background()
	mut ctx, mut cancel := bctx.with_cancel(mut bg, bctx.ContextOptions{
		max_callbacks: 8
		max_children:  4
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		cancel.close()
		ctx.destroy()
	}

	if mut h := run_stress[int, int](mut ctx, StressConfig{
		seed:           seed
		worker_count:   1
		ops_per_worker: 2
		max_callbacks:  4
		max_children:   2
	}, stress_worker_returns_canceled_err, unsafe { nil }) {
		h.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_stress_failed
		errors.destroy_error(err)
	}

	// Multi-worker case under TSan: canceled workers on an active parent still fail closed with 0 leaks.
	if mut h2 := run_stress[int, int](mut ctx, StressConfig{
		seed:           seed
		worker_count:   3
		ops_per_worker: 2
		max_callbacks:  8
		max_children:   4
	}, stress_worker_returns_canceled_err, unsafe { nil }) {
		h2.destroy()
		assert false
	} else {
		assert errors.code_of(err) == err_stress_failed
		errors.destroy_error(err)
	}
}
