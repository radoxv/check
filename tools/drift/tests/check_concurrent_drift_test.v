module main

import base.clock
import base.context as bctx
import base.errors
import check
import check.concurrent
import drift_v
import kernels.random
import sync
import x.json2

enum RegOpKind {
	read
	write
}

struct RegCmd {
	kind RegOpKind
	val  int
}

fn reg_init(_ voidptr) int {
	return 0
}

fn reg_step(s int, cmd RegCmd, _ voidptr) (int, int, bool) {
	if cmd.kind == .write {
		return cmd.val, 0, true
	}
	return s, s, true
}

fn reg_out_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn reg_const_hash(_ int, _ voidptr) u64 {
	return 0xdeadbeef
}

fn reg_state_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn reg_model_const_hash() concurrent.Model[int, RegCmd, int] {
	return concurrent.Model[int, RegCmd, int]{
		init_fn:    reg_init
		step_fn:    reg_step
		output_eq:  reg_out_eq
		state_hash: reg_const_hash
		state_eq:   reg_state_eq
	}
}

fn reg_model_nomemo() concurrent.Model[int, RegCmd, int] {
	return concurrent.Model[int, RegCmd, int]{
		init_fn:   reg_init
		step_fn:   reg_step
		output_eq: reg_out_eq
	}
}

fn sched_step_complete(actor_id int, actor_step int, _ &clock.ManualClock, _ voidptr) concurrent.ActorStepResult {
	_ = actor_id
	if actor_step >= 1 {
		return concurrent.ActorStepResult{
			status:     .completed
			advance_ns: 10
		}
	}
	return concurrent.ActorStepResult{
		status:     .yielded
		advance_ns: 5
	}
}

fn sched_step_deadlock(_ int, _ int, _ &clock.ManualClock, _ voidptr) concurrent.ActorStepResult {
	return concurrent.ActorStepResult{
		status: .blocked
	}
}

struct StressCounter {
mut:
	mtx &sync.Mutex = unsafe { nil }
	val int
}

fn stress_counter_op(mut _ bctx.Context, worker_id int, _ int, mut _ random.Rng, mut hist concurrent.History[RegCmd, int], user_data voidptr) ! {
	mut sc := unsafe { &StressCounter(user_data) }
	cmd := RegCmd{
		kind: .write
		val:  worker_id + 1
	}
	h := hist.record_invoke(worker_id, cmd)!
	sc.mtx.lock()
	sc.val = cmd.val
	sc.mtx.unlock()
	hist.record_return(h, 0)!
}

struct DriftDporModel {
	mode          int
	ops_per_actor int
mut:
	calls        int
	flip_on_call int
	regs         [8]int
	lock_a       int
	lock_b       int
	states       []u64
}

fn (mut m DriftDporModel) add_state(h u64) {
	for x in m.states {
		if x == h {
			return
		}
	}
	mut next := []u64{len: m.states.len + 1}
	for i := 0; i < m.states.len; i++ {
		next[i] = m.states[i]
	}
	next[m.states.len] = h
	if m.states.cap > 0 {
		unsafe { m.states.free() }
	}
	m.states = next
}

fn (mut m DriftDporModel) destroy_states() {
	if m.states.cap > 0 {
		unsafe { m.states.free() }
	}
	m.states = []u64{}
}

fn drift_dpor_sets_eq(a []u64, b []u64) bool {
	if a.len != b.len {
		return false
	}
	for x in a {
		mut found := false
		for y in b {
			if x == y {
				found = true
				break
			}
		}
		if !found {
			return false
		}
	}
	return true
}

fn drift_dpor_reset(_ check.Seed, ud voidptr) ! {
	mut m := unsafe { &DriftDporModel(ud) }
	for i := 0; i < 8; i++ {
		m.regs[i] = 0
	}
	m.lock_a = -1
	m.lock_b = -1
}

fn drift_dpor_probe_bad_blocked(_ int, _ int, _ &clock.ManualClock, _ voidptr) concurrent.DporProbeResult {
	return concurrent.DporProbeResult{
		availability: .blocked
		block_effect: .local_pure
	}
}

fn drift_dpor_step_unset(_ int, _ int, _ &clock.ManualClock, _ voidptr) concurrent.DporStepResult {
	return concurrent.DporStepResult{
		status: .completed
	}
}

fn drift_dpor_step_nondet(actor int, _ int, _ &clock.ManualClock, ud voidptr) concurrent.DporStepResult {
	mut m := unsafe { &DriftDporModel(ud) }
	m.calls++
	if m.calls == m.flip_on_call {
		return concurrent.dpor_step_access(.completed, 999, .write)
	}
	m.regs[0] = actor + 1
	return concurrent.dpor_step_access(.completed, 1, .write)
}

fn drift_dpor_probe(actor int, step int, _ &clock.ManualClock, ud voidptr) concurrent.DporProbeResult {
	m := unsafe { &DriftDporModel(ud) }
	if m.mode == 1 {
		if actor == 2 {
			return concurrent.dpor_enabled()
		}
		if actor == 0 {
			if step == 0 {
				return if m.lock_a == -1 {
					concurrent.dpor_enabled()
				} else {
					concurrent.dpor_blocked_access(1, .write)
				}
			}
			if step == 1 {
				return if m.lock_b == -1 {
					concurrent.dpor_enabled()
				} else {
					concurrent.dpor_blocked_access(2, .write)
				}
			}
			return concurrent.dpor_enabled()
		}
		if step == 0 {
			return if m.lock_b == -1 {
				concurrent.dpor_enabled()
			} else {
				concurrent.dpor_blocked_access(2, .write)
			}
		}
		if step == 1 {
			return if m.lock_a == -1 {
				concurrent.dpor_enabled()
			} else {
				concurrent.dpor_blocked_access(1, .write)
			}
		}
	}
	return concurrent.dpor_enabled()
}

fn drift_dpor_step(actor int, step int, _ &clock.ManualClock, ud voidptr) concurrent.DporStepResult {
	mut m := unsafe { &DriftDporModel(ud) }
	if m.mode == 0 {
		// 3xK partial(last op shared)
		shared := step == m.ops_per_actor - 1
		res_id := if shared { u64(100) } else { u64(actor + 1) }
		if shared {
			m.regs[7] = m.regs[7] * 31 + (actor + 1) * 7 + step
		} else {
			m.regs[actor] += step + 1
		}
		st := if step + 1 >= m.ops_per_actor {
			concurrent.ActorStepStatus.completed
		} else {
			concurrent.ActorStepStatus.yielded
		}
		return concurrent.dpor_step_access(st, res_id, .write)
	}
	if m.mode == 1 {
		// AB-BA + independent actor 2
		if actor == 2 {
			m.regs[2] += step + 1
			st := if step >= 1 {
				concurrent.ActorStepStatus.completed
			} else {
				concurrent.ActorStepStatus.yielded
			}
			return concurrent.dpor_step_access(st, 99, .write)
		}
		if actor == 0 {
			if step == 0 {
				m.lock_a = 0
				return concurrent.dpor_step_access(.yielded, 1, .write)
			}
			if step == 1 {
				m.lock_b = 0
				m.regs[0] = m.regs[0] * 10 + 1
				return concurrent.dpor_step_access(.yielded, 2, .write)
			}
			m.lock_b = -1
			m.lock_a = -1
			return concurrent.dpor_step_access2(.completed, concurrent.ResourceAccess{
				resource_id: 1
				kind:        .write
			}, concurrent.ResourceAccess{
				resource_id: 2
				kind:        .write
			})
		}
		if step == 0 {
			m.lock_b = 1
			return concurrent.dpor_step_access(.yielded, 2, .write)
		}
		if step == 1 {
			m.lock_a = 1
			m.regs[0] = m.regs[0] * 10 + 2
			return concurrent.dpor_step_access(.yielded, 1, .write)
		}
		m.lock_a = -1
		m.lock_b = -1
		return concurrent.dpor_step_access2(.completed, concurrent.ResourceAccess{
			resource_id: 1
			kind:        .write
		}, concurrent.ResourceAccess{
			resource_id: 2
			kind:        .write
		})
	}
	// mode 2: opaque + advance_ns > 0 conservative conflict
	m.regs[0] = m.regs[0] * 10 + (actor + 1)
	if actor == 0 {
		return concurrent.dpor_step_opaque(.completed, 0, 0)
	}
	if actor == 1 {
		return concurrent.dpor_step_local(.completed, 10, 0)
	}
	return concurrent.dpor_step_local(.completed, 0, 0)
}

fn drift_dpor_term(status concurrent.ScheduleStatus, _ int, _ &clock.ManualClock, ud voidptr) {
	mut m := unsafe { &DriftDporModel(ud) }
	mut h := u64(0x9e3779b97f4a7c15) ^ (u64(int(status)) << 56)
	for i := 0; i < 8; i++ {
		h = h * u64(0x100000001b3) ^ u64(m.regs[i])
	}
	h = h * u64(0x100000001b3) ^ u64(m.lock_a + 2) ^ (u64(m.lock_b + 2) << 8)
	m.add_state(h)
}

fn run_concurrent_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut reason := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut float_out := 0.0
	mut float_sec := 0.0
	mut bool_out := false
	mut bool_sec := false
	mut text_out := ''
	mut hex_out := ''
	mut witness_ids := []json2.Any{}
	mut observed_writes := []string{}
	mut state_before := ''
	mut state_after := ''

	match op {
		'history_zero_invoke' {
			actor := int(ctx.when_int(case_id, 'int_input')!)
			mut h := concurrent.History[int, int]{}
			if _ := h.record_invoke(actor, 1) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'history_inverted_interval' {
			inv_ts := u64(ctx.when_int(case_id, 'int_input')!)
			ret_ts := u64(ctx.when_int(case_id, 'int_arg')!)
			mut h := concurrent.new_history[int, int](concurrent.HistoryConfig{
				max_ops:        4
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			len_before := h.len()
			if _ := h.add_operation(concurrent.Operation[int, int]{
				actor_id:  0
				invoke_ts: inv_ts
				return_ts: ret_ts
				completed: true
				input:     1
				output:    1
			}) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			state_before = '${len_before}'
			state_after = '${h.len()}'
		}
		'history_full_atomic' {
			max_ops := int(ctx.when_int(case_id, 'int_input')!)
			mut h := concurrent.new_history[int, int](concurrent.HistoryConfig{
				max_ops:        max_ops
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			for i := 0; i < max_ops; i++ {
				_ = h.record_invoke(i, i)!
			}
			len_before := h.len()
			if _ := h.record_invoke(0, 99) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = h.len() == len_before
			state_before = '${len_before}'
			state_after = '${h.len()}'
		}
		'lin_overlap_writes_const_hash' {
			v1 := int(ctx.when_int(case_id, 'int_input')!)
			v2 := int(ctx.when_int(case_id, 'int_arg')!)
			mut h := concurrent.new_history[RegCmd, int](concurrent.HistoryConfig{
				max_ops:        8
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 1
				return_ts: 4
				completed: true
				input:     RegCmd{
					kind: .write
					val:  v1
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  1
				invoke_ts: 1
				return_ts: 4
				completed: true
				input:     RegCmd{
					kind: .write
					val:  v2
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 5
				return_ts: 6
				completed: true
				input:     RegCmd{
					kind: .read
				}
				output:    v1
			})!
			mut rep := concurrent.check_linearizability(&h, reg_model_const_hash(), concurrent.CheckConfig{
				max_search_steps: 256
				boundary_order:   .non_strict_before
				pending_policy:   .reject_incomplete
				memo_policy:      .exact_hash_and_eq
				max_memo_entries: 64
			})!
			defer {
				rep.destroy()
			}
			status = rep.status.str()
			for wid in rep.linearization_order {
				witness_ids << json2.Any(wid)
			}
			bool_out = rep.linearizable && rep.linearization_order == [1, 0, 2]
			observed_writes = ['state']
		}
		'lin_stale_read' {
			mut h := concurrent.new_history[RegCmd, int](concurrent.HistoryConfig{
				max_ops:        8
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 1
				return_ts: 2
				completed: true
				input:     RegCmd{
					kind: .write
					val:  1
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 3
				return_ts: 4
				completed: true
				input:     RegCmd{
					kind: .write
					val:  2
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  1
				invoke_ts: 5
				return_ts: 6
				completed: true
				input:     RegCmd{
					kind: .read
				}
				output:    1
			})!
			mut rep := concurrent.check_linearizability(&h, reg_model_nomemo(), concurrent.CheckConfig{
				max_search_steps: 256
				boundary_order:   .non_strict_before
				pending_policy:   .reject_incomplete
				memo_policy:      .disabled
			})!
			defer {
				rep.destroy()
			}
			status = rep.status.str()
			bool_out = rep.linearizable
			bool_sec = rep.counterexample.deepest_valid_prefix.len == 2
				&& rep.counterexample.blocking_op_ids.len > 0
			observed_writes = ['state']
		}
		'lin_boundary_order' {
			val := int(ctx.when_int(case_id, 'int_input')!)
			mut h := concurrent.new_history[RegCmd, int](concurrent.HistoryConfig{
				max_ops:        4
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 1
				return_ts: 2
				completed: true
				input:     RegCmd{
					kind: .write
					val:  val
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  1
				invoke_ts: 2
				return_ts: 3
				completed: true
				input:     RegCmd{
					kind: .read
				}
				output:    0
			})!
			mut rep_strict := concurrent.check_linearizability(&h, reg_model_nomemo(),
				concurrent.CheckConfig{
					max_search_steps: 256
					boundary_order:   .strict_before_only
					pending_policy:   .reject_incomplete
					memo_policy:      .disabled
				})!
			defer {
				rep_strict.destroy()
			}
			mut rep_nonstrict := concurrent.check_linearizability(&h, reg_model_nomemo(),
				concurrent.CheckConfig{
					max_search_steps: 256
					boundary_order:   .non_strict_before
					pending_policy:   .reject_incomplete
					memo_policy:      .disabled
				})!
			defer {
				rep_nonstrict.destroy()
			}
			bool_out = rep_strict.linearizable
			bool_sec = rep_nonstrict.linearizable
			observed_writes = ['state']
		}
		'lin_pending_policies' {
			mut h := concurrent.new_history[RegCmd, int](concurrent.HistoryConfig{
				max_ops:        4
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 1
				return_ts: 0
				completed: false
				input:     RegCmd{
					kind: .write
					val:  7
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  1
				invoke_ts: 2
				return_ts: 3
				completed: true
				input:     RegCmd{
					kind: .read
				}
				output:    7
			})!
			if mut rep_rej := concurrent.check_linearizability(&h, reg_model_nomemo(),
				concurrent.CheckConfig{
					max_search_steps: 256
					boundary_order:   .non_strict_before
					pending_policy:   .reject_incomplete
					memo_policy:      .disabled
				}) {
				rep_rej.destroy()
			} else {
				int_out = i64(errors.code_of(err))
				errors.destroy_error(err)
			}
			mut rep_allow := concurrent.check_linearizability(&h, reg_model_nomemo(),
				concurrent.CheckConfig{
					max_search_steps: 256
					boundary_order:   .non_strict_before
					pending_policy:   .allow_omit_or_linearize
					memo_policy:      .disabled
				})!
			defer {
				rep_allow.destroy()
			}
			bool_out = rep_allow.linearizable
			observed_writes = ['state']
		}
		'lin_budget_exhausted' {
			budget := u64(ctx.when_int(case_id, 'int_input')!)
			mut h := concurrent.new_history[RegCmd, int](concurrent.HistoryConfig{
				max_ops:        4
				timestamp_mode: .sequence_counter
			})!
			defer {
				h.destroy()
			}
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 1
				return_ts: 4
				completed: true
				input:     RegCmd{
					kind: .write
					val:  1
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  1
				invoke_ts: 1
				return_ts: 4
				completed: true
				input:     RegCmd{
					kind: .write
					val:  2
				}
				output:    0
			})!
			h.add_operation(concurrent.Operation[RegCmd, int]{
				actor_id:  0
				invoke_ts: 5
				return_ts: 6
				completed: true
				input:     RegCmd{
					kind: .read
				}
				output:    1
			})!
			mut rep := concurrent.check_linearizability(&h, reg_model_nomemo(), concurrent.CheckConfig{
				max_search_steps: budget
				boundary_order:   .non_strict_before
				pending_policy:   .reject_incomplete
				memo_policy:      .disabled
			})!
			defer {
				rep.destroy()
			}
			status = rep.status.str()
			bool_out = rep.linearizable
			observed_writes = ['state']
		}
		'schedule_pct_and_deadlock' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			bug_depth := int(ctx.when_int(case_id, 'int_arg')!)
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			wall := clock.now_utc()
			mut rep_pct := concurrent.run_schedule(concurrent.ScheduleConfig{
				seed:            s
				policy:          .pct_bug_depth
				actor_count:     2
				max_steps:       10
				bug_depth:       bug_depth
				initial_wall:    wall
				initial_mono_ns: 0
			}, sched_step_complete, unsafe { nil }, unsafe { nil })!
			defer {
				rep_pct.destroy()
			}
			mut rep_replay := concurrent.replay_schedule(&rep_pct.schedule, sched_step_complete,
				unsafe { nil }, unsafe { nil })!
			defer {
				rep_replay.destroy()
			}
			mut rep_dl := concurrent.run_schedule(concurrent.ScheduleConfig{
				seed:            s
				policy:          .round_robin
				actor_count:     2
				max_steps:       10
				bug_depth:       0
				initial_wall:    wall
				initial_mono_ns: 0
			}, sched_step_deadlock, unsafe { nil }, unsafe { nil })!
			defer {
				rep_dl.destroy()
			}
			status = rep_dl.status.str()
			bool_out = rep_pct.passed && rep_replay.passed
				&& rep_pct.final_mono_ns == rep_replay.final_mono_ns
				&& rep_pct.schedule.choices.len == rep_replay.schedule.choices.len
			bool_sec = !rep_dl.passed && rep_dl.status == .deadlocked
			observed_writes = ['state']
		}
		'stress_linearizable' {
			workers := int(ctx.when_int(case_id, 'int_input')!)
			ops_per := int(ctx.when_int(case_id, 'int_arg')!)
			s := check.seed_from_u64(1234, .pcg32_v1)!
			mut bg := bctx.background()
			mut sc := StressCounter{
				mtx: sync.new_mutex()
			}
			defer {
				sc.mtx.destroy()
				unsafe { free(sc.mtx) }
			}
			mut hist := concurrent.run_stress[RegCmd, int](mut bg, concurrent.StressConfig{
				seed:           s
				worker_count:   workers
				ops_per_worker: ops_per
				max_callbacks:  16
				max_children:   8
			}, stress_counter_op, voidptr(&sc))!
			defer {
				hist.destroy()
			}
			mut rep := concurrent.check_linearizability(&hist, reg_model_const_hash(),
				concurrent.CheckConfig{
					max_search_steps: 4096
					boundary_order:   .non_strict_before
					pending_policy:   .reject_incomplete
					memo_policy:      .exact_hash_and_eq
					max_memo_entries: 512
				})!
			defer {
				rep.destroy()
			}
			status = rep.status.str()
			int_out = i64(hist.len())
			bool_out = rep.linearizable && hist.len() == workers * ops_per
			observed_writes = ['state']
		}
		'dpor_fail_closed' {
			s := check.seed_from_u64(42, .pcg32_v1)!
			wall := clock.parse('2026-01-01T00:00:00Z')!
			mut cfg_ok := false
			if _ := (concurrent.DporConfig{}).validate() {
			} else {
				cfg_ok = errors.code_of(err) == concurrent.err_invalid_config
				errors.destroy_error(err)
			}
			valid_cfg := concurrent.DporConfig{
				seed:            s
				actor_count:     2
				max_steps:       4
				max_schedules:   16
				reduction:       .dpor_sleep_sets
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}
			mut dm := DriftDporModel{
				flip_on_call: 3
			}
			mut eff_ok := false
			if mut r := concurrent.explore_dpor(valid_cfg, drift_dpor_reset,
				concurrent.dpor_always_enabled, drift_dpor_step_unset, unsafe { nil },
				unsafe { nil }, voidptr(&dm)) {
				r.destroy()
			} else {
				eff_ok = errors.code_of(err) == concurrent.err_invalid_operation
				errors.destroy_error(err)
			}
			mut blk_ok := false
			if mut r := concurrent.explore_dpor(valid_cfg, drift_dpor_reset,
				drift_dpor_probe_bad_blocked, drift_dpor_step_nondet, unsafe { nil },
				unsafe { nil }, voidptr(&dm)) {
				r.destroy()
			} else {
				blk_ok = errors.code_of(err) == concurrent.err_invalid_operation
				errors.destroy_error(err)
			}
			mut nil_ok := false
			if _ := concurrent.replay_dpor_trace(unsafe { nil }, drift_dpor_reset,
				concurrent.dpor_always_enabled, drift_dpor_step_nondet, unsafe { nil },
				voidptr(&dm)) {
			} else {
				nil_ok = errors.code_of(err) == concurrent.err_uninitialized
				errors.destroy_error(err)
			}
			bool_out = cfg_ok && eff_ok
			bool_sec = blk_ok && nil_ok
			if mut r := concurrent.explore_dpor(valid_cfg, drift_dpor_reset,
				concurrent.dpor_always_enabled, drift_dpor_step_nondet, unsafe { nil },
				unsafe { nil }, voidptr(&dm)) {
				r.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'dpor_complete_and_replay' {
			actors := int(ctx.when_int(case_id, 'int_input')!)
			ops := int(ctx.when_int(case_id, 'int_arg')!)
			s := check.seed_from_u64(77, .xoshiro256ss_v1)!
			wall := clock.parse('2026-01-01T00:00:00Z')!
			mut g_ex := DriftDporModel{
				mode:          0
				ops_per_actor: ops
			}
			mut g_dp := DriftDporModel{
				mode:          0
				ops_per_actor: ops
			}
			mut a_ex := DriftDporModel{
				mode: 1
			}
			mut a_dp := DriftDporModel{
				mode: 1
			}
			defer {
				g_ex.destroy_states()
				g_dp.destroy_states()
				a_ex.destroy_states()
				a_dp.destroy_states()
			}
			mut rep_g_ex := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     actors
				max_steps:       actors * ops
				max_schedules:   5000
				reduction:       .exhaustive_none
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, concurrent.dpor_always_enabled, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&g_ex))!
			defer {
				rep_g_ex.destroy()
			}
			mut rep_g_dp := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     actors
				max_steps:       actors * ops
				max_schedules:   5000
				reduction:       .dpor_sleep_sets
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, concurrent.dpor_always_enabled, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&g_dp))!
			defer {
				rep_g_dp.destroy()
			}
			mut rep_a_ex := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     3
				max_steps:       10
				max_schedules:   500
				reduction:       .exhaustive_none
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, drift_dpor_probe, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&a_ex))!
			defer {
				rep_a_ex.destroy()
			}
			mut rep_a_dp := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     3
				max_steps:       10
				max_schedules:   500
				reduction:       .dpor_sleep_sets
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, drift_dpor_probe, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&a_dp))!
			defer {
				rep_a_dp.destroy()
			}
			rr := concurrent.replay_dpor_trace(&rep_a_dp.failing_trace, drift_dpor_reset,
				drift_dpor_probe, drift_dpor_step, unsafe { nil }, voidptr(&a_dp))!
			status = rep_a_dp.status.str()
			int_out = i64(rep_g_dp.schedules_run)
			int_sec = i64(rep_a_dp.schedules_run)
			bool_out = rep_g_ex.passed && rep_g_dp.passed && rep_g_ex.schedules_run == 1680
				&& drift_dpor_sets_eq(g_ex.states, g_dp.states)
			bool_sec = rep_a_ex.deadlocks_found > 0 && rep_a_dp.deadlocks_found == 1
				&& drift_dpor_sets_eq(a_ex.states, a_dp.states) && rr.status == .deadlocked
			observed_writes = ['state', 'out']
		}
		'dpor_opaque_and_budget' {
			actors := int(ctx.when_int(case_id, 'int_input')!)
			tight_sched := int(ctx.when_int(case_id, 'int_arg')!)
			s := check.seed_from_u64(88, .xoshiro256ss_v1)!
			wall := clock.parse('2026-01-01T00:00:00Z')!
			mut m_full := DriftDporModel{
				mode: 2
			}
			mut m_bud := DriftDporModel{
				mode: 2
			}
			defer {
				m_full.destroy_states()
				m_bud.destroy_states()
			}
			mut rep_full := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     actors
				max_steps:       6
				max_schedules:   64
				reduction:       .dpor_sleep_sets
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, concurrent.dpor_always_enabled, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&m_full))!
			defer {
				rep_full.destroy()
			}
			mut rep_bud := concurrent.explore_dpor(concurrent.DporConfig{
				seed:            s
				actor_count:     actors
				max_steps:       6
				max_schedules:   tight_sched
				reduction:       .dpor_sleep_sets
				stop_policy:     .explore_all
				initial_wall:    wall
				initial_mono_ns: 0
			}, drift_dpor_reset, concurrent.dpor_always_enabled, drift_dpor_step, unsafe { nil },
				drift_dpor_term, voidptr(&m_bud))!
			defer {
				rep_bud.destroy()
			}
			status = rep_bud.status.str()
			int_out = i64(rep_full.schedules_run)
			int_sec = i64(rep_bud.schedules_run)
			bool_out = rep_full.passed && !rep_full.budget_exhausted && m_full.states.len == 6
			bool_sec = !rep_bud.passed && rep_bud.budget_exhausted
			observed_writes = ['state']
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut frame_map := map[string]json2.Any{}
	if 'state' !in observed_writes {
		if state_before != '' || state_after != '' {
			mut st := map[string]json2.Any{}
			st['before'] = json2.Any(state_before)
			st['after'] = json2.Any(state_after)
			frame_map['state'] = json2.Any(st)
		} else {
			frame_map['state'] = json2.Any(0)
		}
	}
	if 'out' !in observed_writes {
		frame_map['out'] = json2.Any(0)
	}
	if frame_map.len > 0 {
		frame_json := json2.Any(frame_map).json_str()
		defer {
			unsafe {
				frame_json.free()
				if state_before != '' {
					state_before.free()
				}
				if state_after != '' {
					state_after.free()
				}
			}
		}
		ctx.check_frame(case_id, frame_json)!
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['status'] = json2.Any(status)
	obs_map['reason'] = json2.Any(reason)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['float_output'] = json2.Any(float_out)
	obs_map['float_secondary'] = json2.Any(float_sec)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['text_output'] = json2.Any(text_out)
	obs_map['hex_output'] = json2.Any(hex_out)
	obs_map['witness_ids'] = json2.Any(witness_ids)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_check_concurrent_contract() ! {
	cases := [
		'history-zero-value-fails-closed',
		'history-invalid-interval-rejected',
		'history-full-rejected-atomic',
		'linearizability-overlapping-writes-witness-under-hash-collision',
		'linearizability-stale-read-counterexample',
		'linearizability-boundary-order-distinction',
		'linearizability-incomplete-op-policies',
		'linearizability-budget-exhausted-honest',
		'schedule-pct-replay-and-deadlock-detected',
		'stress-run-joins-and-records-linearizable-history',
		'dpor-config-unset-effect-and-divergence-rejected',
		'dpor-completeness-pruning-and-deadlock-replay',
		'dpor-conservative-opaque-clock-and-budget-honest',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'check-concurrent'
		test:     'tools.drift.tests.check_concurrent_drift_test#test_check_concurrent_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_concurrent_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
