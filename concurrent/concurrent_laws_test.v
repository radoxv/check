module concurrent

import base.clock
import base.context as bctx
import base.errors
import check
import kernels.random
import sync

// Independent brute-force subset + permutation oracle for small histories (n <= 6).
fn bf_precedes(a Operation[int, int], b Operation[int, int], order BoundaryOrder) bool {
	if !a.completed {
		return false
	}
	if order == .strict_before_only {
		return a.return_ts < b.invoke_ts
	}
	return a.return_ts <= b.invoke_ts
}

fn bf_dfs[S](ops []Operation[int, int], model Model[S, int, int], order BoundaryOrder, state S, used_mask u32, completed_mask u32) bool {
	if (used_mask & completed_mask) == completed_mask {
		return true
	}
	n := ops.len
	for i := 0; i < n; i++ {
		bit := u32(1) << u32(i)
		if (used_mask & bit) != 0 {
			continue
		}
		mut prereq_ok := true
		for j := 0; j < n; j++ {
			if i == j {
				continue
			}
			if bf_precedes(ops[j], ops[i], order) && (used_mask & (u32(1) << u32(j))) == 0 {
				prereq_ok = false
				break
			}
		}
		if !prereq_ok {
			continue
		}
		ns, out, allowed := model.step_fn(state, ops[i].input, model.user_data)
		if !allowed {
			continue
		}
		if ops[i].completed && !model.output_eq(ops[i].output, out, model.user_data) {
			continue
		}
		if bf_dfs[S](ops, model, order, ns, used_mask | bit, completed_mask) {
			return true
		}
	}
	return false
}

fn brute_force_oracle[S](h &History[int, int], model Model[S, int, int], order BoundaryOrder) bool {
	n := h.len()
	mut ops := []Operation[int, int]{cap: n}
	defer {
		unsafe { ops.free() }
	}
	mut comp_mask := u32(0)
	for i := 0; i < n; i++ {
		op := h.at(i) or {
			errors.destroy_error(err)
			return false
		}
		ops << op
		if op.completed {
			comp_mask |= (u32(1) << u32(i))
		}
	}
	return bf_dfs[S](ops, model, order, model.init_fn(model.user_data), 0, comp_mask)
}

fn verify_witness[S](h &History[int, int], model Model[S, int, int], order BoundaryOrder, witness []int) bool {
	n := h.len()
	mut ops := []Operation[int, int]{cap: n}
	defer {
		unsafe { ops.free() }
	}
	for i := 0; i < n; i++ {
		op := h.at(i) or {
			errors.destroy_error(err)
			return false
		}
		ops << op
	}
	mut seen := []bool{len: n, init: false}
	defer {
		unsafe { seen.free() }
	}
	mut st := model.init_fn(model.user_data)
	for idx in witness {
		if idx < 0 || idx >= n || seen[idx] {
			return false
		}
		for j := 0; j < n; j++ {
			if j != idx && bf_precedes(ops[j], ops[idx], order) && !seen[j] {
				return false
			}
		}
		ns, out, allowed := model.step_fn(st, ops[idx].input, model.user_data)
		if !allowed {
			return false
		}
		if ops[idx].completed && !model.output_eq(ops[idx].output, out, model.user_data) {
			return false
		}
		st = ns
		seen[idx] = true
	}
	for i := 0; i < n; i++ {
		if ops[i].completed && !seen[i] {
			return false
		}
	}
	return true
}

// Register model (pure POD).
fn law_reg_init(_ voidptr) int {
	return 0
}

fn law_reg_step(s int, inp int, _ voidptr) (int, int, bool) {
	if inp > 0 {
		return inp, inp, true
	}
	return s, s, true
}

fn law_int_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn law_reg_hash(s int, _ voidptr) u64 {
	return u64(s)
}

fn law_reg_hash_zero(_ int, _ voidptr) u64 {
	return 0
}

// Bounded FIFO queue model (pure POD fixed array).
struct QueueState {
mut:
	buf   [8]int
	head  int
	tail  int
	count int
}

fn law_q_init(_ voidptr) QueueState {
	return QueueState{}
}

// input: >0 means enqueue(input), 0 means dequeue() (-1 if empty)
fn law_q_step(s QueueState, inp int, _ voidptr) (QueueState, int, bool) {
	if inp > 0 {
		if s.count >= 4 {
			return s, -1, false
		}
		mut ns := s
		ns.buf[ns.tail] = inp
		ns.tail = (ns.tail + 1) % 8
		ns.count++
		return ns, inp, true
	}
	if s.count == 0 {
		return s, -1, true
	}
	mut ns := s
	val := ns.buf[ns.head]
	ns.head = (ns.head + 1) % 8
	ns.count--
	return ns, val, true
}

fn law_q_hash(s QueueState, _ voidptr) u64 {
	mut h := u64(s.count)
	for i := 0; i < s.count; i++ {
		idx := (s.head + i) % 8
		h = h * u64(1315423911) ^ u64(s.buf[idx])
	}
	return h
}

fn law_q_hash_zero(_ QueueState, _ voidptr) u64 {
	return 0
}

fn law_q_eq(a QueueState, b QueueState, _ voidptr) bool {
	if a.count != b.count {
		return false
	}
	for i := 0; i < a.count; i++ {
		if a.buf[(a.head + i) % 8] != b.buf[(b.head + i) % 8] {
			return false
		}
	}
	return true
}

fn test_law_linearizability_vs_brute_force_register_and_queue() {
	seed := check.seed_from_u64(202601, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rng := seed.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}

	reg_model_norm := Model[int, int, int]{
		init_fn:    law_reg_init
		step_fn:    law_reg_step
		output_eq:  law_int_eq
		state_hash: law_reg_hash
		state_eq:   law_int_eq
	}
	reg_model_zero := Model[int, int, int]{
		init_fn:    law_reg_init
		step_fn:    law_reg_step
		output_eq:  law_int_eq
		state_hash: law_reg_hash_zero
		state_eq:   law_int_eq
	}
	q_model_norm := Model[QueueState, int, int]{
		init_fn:    law_q_init
		step_fn:    law_q_step
		output_eq:  law_int_eq
		state_hash: law_q_hash
		state_eq:   law_q_eq
	}
	q_model_zero := Model[QueueState, int, int]{
		init_fn:    law_q_init
		step_fn:    law_q_step
		output_eq:  law_int_eq
		state_hash: law_q_hash_zero
		state_eq:   law_q_eq
	}

	mut h := new_history[int, int](HistoryConfig{
		max_ops:        6
		timestamp_mode: .sequence_counter
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		h.destroy()
	}

	for trial := 0; trial < 30; trial++ {
		h.reset()
		n := 2 + int(rng.next_u64_bounded(4) or {
			errors.destroy_error(err)
			assert false
			return
		})
		for i := 0; i < n; i++ {
			t0 := rng.next_u64_bounded(6) or {
				errors.destroy_error(err)
				assert false
				return
			}
			dt := rng.next_u64_bounded(4) or {
				errors.destroy_error(err)
				assert false
				return
			}
			rv := rng.next_u64() or {
				errors.destroy_error(err)
				assert false
				return
			}
			comp := (rv & u64(3)) != 0
			inp := int(rng.next_u64_bounded(3) or {
				errors.destroy_error(err)
				assert false
				return
			})
			out := if inp > 0 {
				inp
			} else {
				int(rng.next_u64_bounded(4) or {
					errors.destroy_error(err)
					assert false
					return
				}) - 1
			}
			h.add_operation(Operation[int, int]{
				actor_id:  i % 3
				invoke_ts: t0
				return_ts: if comp { t0 + dt } else { u64(0) }
				completed: comp
				input:     inp
				output:    out
			}) or {
				errors.destroy_error(err)
				assert false
			}
		}

		for order_idx := 0; order_idx < 2; order_idx++ {
			order := if order_idx == 0 {
				BoundaryOrder.strict_before_only
			} else {
				BoundaryOrder.non_strict_before
			}
			exp_reg := brute_force_oracle[int](&h, reg_model_norm, order)
			for mode in 0 .. 4 {
				memo_pol := if mode == 0 {
					MemoPolicy.disabled
				} else {
					MemoPolicy.exact_hash_and_eq
				}
				memo_cap := if mode == 0 {
					0
				} else if mode == 3 {
					1
				} else {
					128
				}
				m_reg := if mode == 2 { reg_model_zero } else { reg_model_norm }
				mut rep := check_linearizability[int, int, int](&h, m_reg, CheckConfig{
					max_search_steps: 50000
					boundary_order:   order
					pending_policy:   .allow_omit_or_linearize
					memo_policy:      memo_pol
					max_memo_entries: memo_cap
				}) or {
					errors.destroy_error(err)
					assert false
					return
				}
				if exp_reg {
					assert rep.status == .linearizable
					assert rep.linearizable
					assert verify_witness[int](&h, m_reg, order, rep.linearization_order)
				} else {
					assert rep.status == .non_linearizable
					assert !rep.linearizable
				}
				rep.destroy()
			}

			exp_q := brute_force_oracle[QueueState](&h, q_model_norm, order)
			for mode in 0 .. 4 {
				memo_pol := if mode == 0 {
					MemoPolicy.disabled
				} else {
					MemoPolicy.exact_hash_and_eq
				}
				memo_cap := if mode == 0 {
					0
				} else if mode == 3 {
					1
				} else {
					128
				}
				m_q := if mode == 2 { q_model_zero } else { q_model_norm }
				mut rep_q := check_linearizability[QueueState, int, int](&h, m_q, CheckConfig{
					max_search_steps: 50000
					boundary_order:   order
					pending_policy:   .allow_omit_or_linearize
					memo_policy:      memo_pol
					max_memo_entries: memo_cap
				}) or {
					errors.destroy_error(err)
					assert false
					return
				}
				if exp_q {
					assert rep_q.status == .linearizable
					assert rep_q.linearizable
					assert verify_witness[QueueState](&h, m_q, order, rep_q.linearization_order)
				} else {
					assert rep_q.status == .non_linearizable
					assert !rep_q.linearizable
				}
				rep_q.destroy()
			}
		}
	}
}

fn law_sched_step(actor_id int, actor_step int, _ &clock.ManualClock, _ voidptr) ActorStepResult {
	if actor_step >= 2 {
		return ActorStepResult{
			status:     .completed
			advance_ns: u64(actor_id + 1) * 10
		}
	}
	return ActorStepResult{
		status:     .yielded
		advance_ns: u64(actor_id + 1) * 5
	}
}

fn test_law_schedule_replay_equivalence() {
	wall := clock.parse('2026-06-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(99, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	for pol_idx := 0; pol_idx < 3; pol_idx++ {
		pol := if pol_idx == 0 {
			SchedulePolicy.round_robin
		} else if pol_idx == 1 {
			SchedulePolicy.random_seeded
		} else {
			SchedulePolicy.pct_bug_depth
		}
		bd := if pol == .pct_bug_depth { 2 } else { 0 }
		mut rep := run_schedule(ScheduleConfig{
			seed:            seed
			policy:          pol
			actor_count:     3
			max_steps:       12
			bug_depth:       bd
			initial_wall:    wall
			initial_mono_ns: 500
		}, law_sched_step, unsafe { nil }, unsafe { nil }) or {
			errors.destroy_error(err)
			assert false
			return
		}
		mut rep2 := replay_schedule(&rep.schedule, law_sched_step, unsafe { nil }, unsafe { nil }) or {
			rep.destroy()
			errors.destroy_error(err)
			assert false
			return
		}
		assert rep2.status == rep.status
		assert rep2.steps_run == rep.steps_run
		assert rep2.final_mono_ns == rep.final_mono_ns
		assert rep2.schedule.choices.len == rep.schedule.choices.len
		rep2.destroy()
		rep.destroy()
	}
}

struct LawStressReg {
mut:
	mtx    &sync.Mutex = unsafe { nil }
	val    int
	broken bool
}

fn law_stress_worker(mut ctx bctx.Context, worker_id int, op_index int, mut rng random.Rng, mut hist History[int, int], ud voidptr) ! {
	ctx.check()!
	mut reg := unsafe { &LawStressReg(ud) }
	// For broken register: first op writes non-zero, second op reads and gets stale 0.
	mut do_write := op_index == 0
	if !reg.broken {
		rv := rng.next_u64()!
		do_write = (rv & u64(1)) == 0
	}
	if do_write {
		wval := worker_id * 10 + op_index + 1
		h := hist.record_invoke(worker_id, wval)!
		reg.mtx.lock()
		reg.val = wval
		reg.mtx.unlock()
		hist.record_return(h, wval)!
	} else {
		h := hist.record_invoke(worker_id, 0)!
		reg.mtx.lock()
		rval := if reg.broken { 0 } else { reg.val }
		reg.mtx.unlock()
		hist.record_return(h, rval)!
	}
}

fn test_law_stress_tsan_good_and_broken_register() {
	seed := check.seed_from_u64(555, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	model := Model[int, int, int]{
		init_fn:    law_reg_init
		step_fn:    law_reg_step
		output_eq:  law_int_eq
		state_hash: law_reg_hash
		state_eq:   law_int_eq
	}
	mut root := bctx.background()

	// Good mutex-guarded register -> linearizable.
	mut good_reg := LawStressReg{
		mtx:    sync.new_mutex()
		broken: false
	}
	defer {
		good_reg.mtx.destroy()
		unsafe { free(good_reg.mtx) }
	}
	mut good_hist := run_stress[int, int](mut root, StressConfig{
		seed:           seed
		worker_count:   4
		ops_per_worker: 6
		max_callbacks:  16
		max_children:   16
	}, law_stress_worker, voidptr(&good_reg)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		good_hist.destroy()
	}
	mut good_rep := check_linearizability[int, int, int](&good_hist, model, CheckConfig{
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
		good_rep.destroy()
	}
	assert good_rep.status == .linearizable
	assert good_rep.linearizable

	// Broken stale-read register -> non_linearizable.
	mut bad_reg := LawStressReg{
		mtx:    sync.new_mutex()
		broken: true
	}
	defer {
		bad_reg.mtx.destroy()
		unsafe { free(bad_reg.mtx) }
	}
	mut bad_hist := run_stress[int, int](mut root, StressConfig{
		seed:           seed
		worker_count:   3
		ops_per_worker: 4
		max_callbacks:  16
		max_children:   16
	}, law_stress_worker, voidptr(&bad_reg)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		bad_hist.destroy()
	}
	mut bad_rep := check_linearizability[int, int, int](&bad_hist, model, CheckConfig{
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
		bad_rep.destroy()
	}
	assert bad_rep.status == .non_linearizable
	assert !bad_rep.linearizable
}
