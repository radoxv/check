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

// --- AC-74 Differential Completeness Oracle Laws (DPOR vs Exhaustive without budget truncation) ---

struct LawDporStateSet {
mut:
	hashes []u64
}

fn (mut s LawDporStateSet) add(h u64) {
	for x in s.hashes {
		if x == h {
			return
		}
	}
	mut next := []u64{len: s.hashes.len + 1}
	for i := 0; i < s.hashes.len; i++ {
		next[i] = s.hashes[i]
	}
	next[s.hashes.len] = h
	if s.hashes.cap > 0 {
		unsafe { s.hashes.free() }
	}
	s.hashes = next
}

fn (mut s LawDporStateSet) destroy() {
	if s.hashes.cap > 0 {
		unsafe { s.hashes.free() }
	}
	s.hashes = []u64{}
}

fn law_dpor_sets_equal(a []u64, b []u64) bool {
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

// Unified model harness for 15 distinct differential scenarios (0..14).
struct LawDporScenario {
	kind          int
	ops_per_actor int
mut:
	regs   [8]int
	lock_a int
	lock_b int
	buf    int
	c_idx  int
	seen   [4]int
	tmp    [4]int
	states LawDporStateSet
}

fn law_dpor_reset(_ check.Seed, ud voidptr) ! {
	mut m := unsafe { &LawDporScenario(ud) }
	for i := 0; i < 8; i++ {
		m.regs[i] = 0
	}
	for i := 0; i < 4; i++ {
		m.seen[i] = 0
		m.tmp[i] = 0
	}
	m.lock_a = -1
	m.lock_b = -1
	m.buf = 0
	m.c_idx = 0
}

fn law_dpor_probe(actor int, step int, _ &clock.ManualClock, ud voidptr) DporProbeResult {
	m := unsafe { &LawDporScenario(ud) }
	match m.kind {
		3, 4 {
			// AB-BA (+ optional independent actor 2). kind=4 uses opaque blocked probe.
			if actor == 2 {
				return dpor_enabled()
			}
			if actor == 0 {
				if step == 0 {
					return if m.lock_a == -1 {
						dpor_enabled()
					} else if m.kind == 4 {
						dpor_blocked_opaque()
					} else {
						dpor_blocked_access(1, .write)
					}
				}
				if step == 1 {
					return if m.lock_b == -1 {
						dpor_enabled()
					} else if m.kind == 4 {
						dpor_blocked_opaque()
					} else {
						dpor_blocked_access(2, .write)
					}
				}
				return dpor_enabled()
			}
			if step == 0 {
				return if m.lock_b == -1 {
					dpor_enabled()
				} else if m.kind == 4 {
					dpor_blocked_opaque()
				} else {
					dpor_blocked_access(2, .write)
				}
			}
			if step == 1 {
				return if m.lock_a == -1 {
					dpor_enabled()
				} else if m.kind == 4 {
					dpor_blocked_opaque()
				} else {
					dpor_blocked_access(1, .write)
				}
			}
			return dpor_enabled()
		}
		6 {
			// EnableChain: actor 2 blocked until regs[0] == 1.
			if actor == 2 {
				return if m.regs[0] == 1 { dpor_enabled() } else { dpor_blocked_access(1, .read) }
			}
			return dpor_enabled()
		}
		7 {
			// DynamicDisable (actor 1 guarded): actor 1 blocked once regs[0] != 0.
			if actor == 1 {
				return if m.regs[0] == 0 { dpor_enabled() } else { dpor_blocked_access(1, .read) }
			}
			return dpor_enabled()
		}
		12 {
			// Reversed DynamicDisable (actor 0 guarded): actor 0 blocked once regs[0] != 0.
			if actor == 0 {
				return if m.regs[0] == 0 { dpor_enabled() } else { dpor_blocked_access(1, .read) }
			}
			return dpor_enabled()
		}
		9 {
			// Bounded buffer (cap 1): actors 0,1 produce; actor 2 consumes twice.
			if actor < 2 {
				return if m.buf == 0 { dpor_enabled() } else { dpor_blocked_access(1, .write) }
			}
			return if m.buf != 0 { dpor_enabled() } else { dpor_blocked_access(1, .write) }
		}
		else {
			return dpor_enabled()
		}
	}
}

fn law_dpor_step(actor int, step int, _ &clock.ManualClock, ud voidptr) DporStepResult {
	mut m := unsafe { &LawDporScenario(ud) }
	match m.kind {
		0, 1 {
			// 0 = independent 3xK; 1 = partial conflict (last op shared on res 100).
			shared := m.kind == 1 && step == m.ops_per_actor - 1
			res_id := if shared { u64(100) } else { u64(actor + 1) }
			if shared {
				m.regs[7] = m.regs[7] * 31 + (actor + 1) * 7 + step
			} else {
				m.regs[actor] += step + 1
			}
			st := if step + 1 >= m.ops_per_actor {
				ActorStepStatus.completed
			} else {
				ActorStepStatus.yielded
			}
			return dpor_step_access(st, res_id, .write)
		}
		2 {
			// Lost-update / ABA (3 actors: R(1), W(1)).
			if step == 0 {
				m.tmp[actor] = m.regs[0]
				m.seen[actor] = m.regs[0]
				return dpor_step_access(.yielded, 1, .read)
			}
			m.regs[0] = m.tmp[actor] + (actor + 1)
			return dpor_step_access(.completed, 1, .write)
		}
		3, 4 {
			// AB-BA deadlock + independent actor 2.
			if actor == 2 {
				m.regs[2] += step + 1
				st := if step >= 1 { ActorStepStatus.completed } else { ActorStepStatus.yielded }
				return dpor_step_access(st, 99, .write)
			}
			if actor == 0 {
				if step == 0 {
					m.lock_a = 0
					return dpor_step_access(.yielded, 1, .write)
				}
				if step == 1 {
					m.lock_b = 0
					m.regs[0] = m.regs[0] * 10 + 1
					return dpor_step_access(.yielded, 2, .write)
				}
				m.lock_b = -1
				m.lock_a = -1
				return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .write },
					ResourceAccess{ resource_id: 2, kind: .write })
			}
			if step == 0 {
				m.lock_b = 1
				return dpor_step_access(.yielded, 2, .write)
			}
			if step == 1 {
				m.lock_a = 1
				m.regs[0] = m.regs[0] * 10 + 2
				return dpor_step_access(.yielded, 1, .write)
			}
			m.lock_a = -1
			m.lock_b = -1
			return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .write },
				ResourceAccess{ resource_id: 2, kind: .write })
		}
		5 {
			// Abdulla et al. 3-actor R/W chain: p0 R(1); W(2), p1 W(2), p2 W(1).
			if actor == 0 {
				if step == 0 {
					m.seen[0] = m.regs[0]
					return dpor_step_access(.yielded, 1, .read)
				}
				m.regs[1] = m.seen[0] + 1
				return dpor_step_access(.completed, 2, .write)
			}
			if actor == 1 {
				m.regs[1] = 10
				return dpor_step_access(.completed, 2, .write)
			}
			m.regs[0] = 1
			return dpor_step_access(.completed, 1, .write)
		}
		6 {
			// EnableChain: p0 W(2), p1 W(1) enables p2, p2 R(2).
			if actor == 0 {
				m.regs[1] = 1
				return dpor_step_access(.completed, 2, .write)
			}
			if actor == 1 {
				m.regs[0] = 1
				return dpor_step_access(.completed, 1, .write)
			}
			m.seen[2] = m.regs[1]
			return dpor_step_access(.completed, 2, .read)
		}
		7 {
			// DynamicDisable (actor 1 guarded; enabled step declares guard read on res 1!).
			if actor == 0 {
				m.regs[0] = 1
				return dpor_step_access(.completed, 1, .write)
			}
			m.regs[1] = 1
			return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .read },
				ResourceAccess{ resource_id: 2, kind: .write })
		}
		12 {
			// Reversed DynamicDisable (actor 0 guarded; enabled step declares guard read on res 1!).
			if actor == 1 {
				m.regs[0] = 1
				return dpor_step_access(.completed, 1, .write)
			}
			m.regs[1] = 1
			return dpor_step_access2(.completed, ResourceAccess{ resource_id: 1, kind: .read },
				ResourceAccess{ resource_id: 2, kind: .write })
		}
		13 {
			// Adv's 3-actor dynamic conditional counterexample (x=regs[0], y=regs[1], z=regs[2]):
			// actor 0 (A): if z==0 { y=x; Rz,Rx,Wy } else { Rz }
			// actor 1 (b;c): step0 local_pure; step1 z=1, fail iff y==1 (Wz,Ry)
			// actor 2 (C): x=1 (Wx)
			if actor == 0 {
				if m.regs[2] == 0 {
					m.regs[1] = m.regs[0]
					mut accs := [max_dpor_step_accesses]ResourceAccess{}
					accs[0] = ResourceAccess{ resource_id: 3, kind: .read }
					accs[1] = ResourceAccess{ resource_id: 1, kind: .read }
					accs[2] = ResourceAccess{ resource_id: 2, kind: .write }
					return DporStepResult{
						status:       .completed
						effect:       .resource_list
						access_count: 3
						accesses:     accs
					}
				}
				return dpor_step_access(.completed, 3, .read)
			}
			if actor == 1 {
				if step == 0 {
					return dpor_step_local(.yielded, 0, 0)
				}
				m.regs[2] = 1
				st := if m.regs[1] == 1 {
					ActorStepStatus.failed
				} else {
					ActorStepStatus.completed
				}
				mut res := dpor_step_access2(st, ResourceAccess{ resource_id: 3, kind: .write },
					ResourceAccess{ resource_id: 2, kind: .read })
				if st == .failed {
					return DporStepResult{
						status:       .failed
						error_code:   741
						effect:       res.effect
						access_count: res.access_count
						accesses:     res.accesses
					}
				}
				return res
			}
			m.regs[0] = 1
			return dpor_step_access(.completed, 1, .write)
		}
		14 {
			// EarlyFailIndep: actor 0 fails locally; independent actor 1 writes regs[0]=1.
			if actor == 0 {
				return dpor_step_local(.failed, 0, 742)
			}
			m.regs[0] = 1
			return dpor_step_access(.completed, 1, .write)
		}
		8 {
			// Data-dependent dynamic resource: p0 R(1); if 0 W(2) else W(3); p1 W(1); p2 W(2), W(3).
			if actor == 0 {
				if step == 0 {
					m.seen[0] = m.regs[0]
					return dpor_step_access(.yielded, 1, .read)
				}
				if m.seen[0] == 0 {
					m.regs[1] = 1
					return dpor_step_access(.completed, 2, .write)
				}
				m.regs[2] = 1
				return dpor_step_access(.completed, 3, .write)
			}
			if actor == 1 {
				m.regs[0] = 1
				return dpor_step_access(.completed, 1, .write)
			}
			if step == 0 {
				m.regs[1] = 2
				return dpor_step_access(.yielded, 2, .write)
			}
			m.regs[2] = 2
			return dpor_step_access(.completed, 3, .write)
		}
		9 {
			// Bounded buffer (cap 1).
			if actor < 2 {
				m.buf = actor + 1
				return dpor_step_access(.completed, 1, .write)
			}
			m.seen[m.c_idx] = m.buf
			m.c_idx++
			m.buf = 0
			st := if step >= 1 { ActorStepStatus.completed } else { ActorStepStatus.yielded }
			return dpor_step_access(st, 1, .write)
		}
		10 {
			// 3 Readers + 1 Writer (4 actors).
			if actor < 3 {
				m.seen[actor] = m.regs[0]
				return dpor_step_access(.completed, 1, .read)
			}
			m.regs[0] = 7
			return dpor_step_access(.completed, 1, .write)
		}
		else {
			// kind 11: Conservative opaque_global + advance_ns > 0 conflict (3 actors).
			m.regs[0] = m.regs[0] * 10 + (actor + 1)
			if actor == 0 {
				return dpor_step_opaque(.completed, 0, 0)
			}
			if actor == 1 {
				return dpor_step_local(.completed, 10, 0)
			}
			return dpor_step_local(.completed, 0, 0)
		}
	}
}

fn law_dpor_terminal(status ScheduleStatus, _ int, _ &clock.ManualClock, ud voidptr) {
	mut m := unsafe { &LawDporScenario(ud) }
	mut h := u64(0x9e3779b97f4a7c15) ^ (u64(int(status)) << 56)
	for i := 0; i < 8; i++ {
		h = h * u64(0x100000001b3) ^ u64(m.regs[i])
	}
	for i := 0; i < 4; i++ {
		h = h * u64(0x100000001b3) ^ u64(m.seen[i])
	}
	h = h * u64(0x100000001b3) ^ u64(m.lock_a + 2) ^ (u64(m.lock_b + 2) << 8)
	m.states.add(h)
}

// Independent recursive exhaustive enumerator (does not share explore_dpor's driver or replay loop).
struct IndepOracleOut {
mut:
	schedules int
	deadlocks int
	failures  int
	states    LawDporStateSet
}

fn law_dpor_indep_dfs(seed check.Seed, wall clock.Timestamp, actor_count int, max_steps int, kind int, ops int, mut prefix []int, mut out IndepOracleOut) ! {
	mut sc := LawDporScenario{
		kind:          kind
		ops_per_actor: ops
	}
	law_dpor_reset(seed, voidptr(&sc))!
	mut mclk := clock.new_manual_clock(wall, 0)!
	defer {
		mclk.destroy()
	}
	mut steps := []int{len: actor_count}
	mut comp := []bool{len: actor_count}
	defer {
		unsafe {
			steps.free()
			comp.free()
		}
	}
	for a in prefix {
		res := law_dpor_step(a, steps[a], &mclk, voidptr(&sc))
		steps[a]++
		if res.status == .completed {
			comp[a] = true
		} else if res.status == .failed {
			out.schedules++
			out.failures++
			law_dpor_terminal(.actor_failed, prefix.len, &mclk, voidptr(&sc))
			for h in sc.states.hashes {
				out.states.add(h)
			}
			sc.states.destroy()
			return
		}
	}
	mut all_done := true
	mut enabled := []int{cap: actor_count}
	defer {
		unsafe { enabled.free() }
	}
	for a := 0; a < actor_count; a++ {
		if comp[a] {
			continue
		}
		all_done = false
		if law_dpor_probe(a, steps[a], &mclk, voidptr(&sc)).availability == .enabled {
			enabled << a
		}
	}
	if all_done {
		out.schedules++
		law_dpor_terminal(.completed, prefix.len, &mclk, voidptr(&sc))
		for h in sc.states.hashes {
			out.states.add(h)
		}
		sc.states.destroy()
		return
	}
	if enabled.len == 0 {
		out.schedules++
		out.deadlocks++
		law_dpor_terminal(.deadlocked, prefix.len, &mclk, voidptr(&sc))
		for h in sc.states.hashes {
			out.states.add(h)
		}
		sc.states.destroy()
		return
	}
	if prefix.len >= max_steps {
		out.schedules++
		law_dpor_terminal(.step_budget_exhausted, prefix.len, &mclk, voidptr(&sc))
		for h in sc.states.hashes {
			out.states.add(h)
		}
		sc.states.destroy()
		return
	}
	sc.states.destroy()
	for a in enabled {
		prefix << a
		law_dpor_indep_dfs(seed, wall, actor_count, max_steps, kind, ops, mut prefix, mut out)!
		prefix.delete_last()
	}
}

fn test_law_dpor_completeness_oracle_against_exhaustive() {
	wall := clock.parse('2026-01-01T00:00:00Z') or {
		errors.destroy_error(err)
		assert false
		return
	}
	seed := check.seed_from_u64(2026, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}

	// (kind, actors, ops, max_steps, max_schedules)
	// Verified WITHOUT budget truncation against BOTH independent recursive oracle AND .exhaustive_none!
	cases := [
		[0, 3, 3, 9, 2000]!, // 3x3 independent: 1680 -> 1
		[1, 3, 3, 9, 2000]!, // 3x3 partial(last): 1680 -> 6
		[2, 3, 2, 8, 2000]!, // Lost-update/ABA: 90 -> 36
		[3, 3, 3, 10, 2000]!, // AB-BA + independent actor: 68 -> 3
		[4, 2, 3, 8, 2000]!, // AB-BA opaque blocked: 4 -> 3
		[5, 3, 2, 8, 2000]!, // Abdulla 3-actor R/W chain: 12 -> 4
		[6, 3, 1, 8, 2000]!, // EnableChain: 3 -> 2
		[7, 2, 1, 8, 2000]!, // DynamicDisable (actor 1 guarded): 2 -> 2
		[8, 3, 2, 8, 2000]!, // DynResourceSelect: 30 -> 4
		[9, 3, 2, 8, 2000]!, // ProdCons buf=1: 2 -> 2
		[10, 4, 1, 8, 2000]!, // 3 Readers + 1 Writer: 24 -> 8
		[11, 3, 1, 6, 2000]!, // Opaque + advance_ns > 0: 6 -> 6 (zero unsound pruning)
		[12, 2, 1, 8, 2000]!, // Reversed DynamicDisable (actor 0 guarded): 2 -> 2
		[13, 3, 2, 6, 2000]!, // Adv 3-actor dynamic conditional failure: 12 -> <= 6, finds failure!
		[14, 2, 1, 4, 2000]!, // EarlyFailIndep: preserves both (fail, x=0) and (fail, x=1)!
	]!

	for c in cases {
		mut sc_ex := LawDporScenario{
			kind:          c[0]
			ops_per_actor: c[2]
		}
		mut sc_dp := LawDporScenario{
			kind:          c[0]
			ops_per_actor: c[2]
		}
		mut rep_ex := explore_dpor(DporConfig{
			seed:            seed
			actor_count:     c[1]
			max_steps:       c[3]
			max_schedules:   c[4]
			reduction:       .exhaustive_none
			stop_policy:     .explore_all
			initial_wall:    wall
			initial_mono_ns: 0
		}, law_dpor_reset, law_dpor_probe, law_dpor_step, unsafe { nil }, law_dpor_terminal,
			voidptr(&sc_ex)) or {
			sc_ex.states.destroy()
			sc_dp.states.destroy()
			errors.destroy_error(err)
			assert false
			return
		}
		mut rep_dp := explore_dpor(DporConfig{
			seed:            seed
			actor_count:     c[1]
			max_steps:       c[3]
			max_schedules:   c[4]
			reduction:       .dpor_sleep_sets
			stop_policy:     .explore_all
			initial_wall:    wall
			initial_mono_ns: 0
		}, law_dpor_reset, law_dpor_probe, law_dpor_step, unsafe { nil }, law_dpor_terminal,
			voidptr(&sc_dp)) or {
			rep_ex.destroy()
			sc_ex.states.destroy()
			sc_dp.states.destroy()
			errors.destroy_error(err)
			assert false
			return
		}

		// Independent recursive oracle cross-check on all models (skip 1680-leaf grids only? No, 1680 takes <1ms!).
		mut indep := IndepOracleOut{}
		mut pref := []int{cap: c[3]}
		law_dpor_indep_dfs(seed, wall, c[1], c[3], c[0], c[2], mut pref, mut indep) or {
			unsafe { pref.free() }
			indep.states.destroy()
			rep_ex.destroy()
			rep_dp.destroy()
			sc_ex.states.destroy()
			sc_dp.states.destroy()
			errors.destroy_error(err)
			assert false
			return
		}
		unsafe { pref.free() }

		assert !rep_ex.budget_exhausted && !rep_dp.budget_exhausted
		assert rep_ex.schedules_run == indep.schedules
		assert rep_ex.status == rep_dp.status
		assert (rep_ex.deadlocks_found > 0) == (rep_dp.deadlocks_found > 0)
		assert (rep_ex.deadlocks_found > 0) == (indep.deadlocks > 0)
		assert (rep_ex.violations_found > 0) == (rep_dp.violations_found > 0)
		assert (rep_dp.violations_found > 0) == ((indep.deadlocks + indep.failures) > 0)
		assert rep_dp.schedules_run <= rep_ex.schedules_run
		assert law_dpor_sets_equal(indep.states.hashes, sc_ex.states.hashes)
		assert law_dpor_sets_equal(indep.states.hashes, sc_dp.states.hashes)
		indep.states.destroy()

		if c[0] == 0 {
			assert rep_ex.schedules_run == 1680 && rep_dp.schedules_run == 1
		} else if c[0] == 1 {
			assert rep_ex.schedules_run == 1680 && rep_dp.schedules_run == 6
		} else if c[0] == 3 {
			assert rep_ex.schedules_run == 68 && rep_dp.schedules_run == 3
		} else if c[0] == 11 {
			// Conservative opaque + clock advance must explore all 6 permutations.
			assert rep_dp.schedules_run == 6 && sc_dp.states.hashes.len == 6
		} else if c[0] == 13 {
			// Adv 3-actor dynamic conditional counterexample MUST find the reachable failure.
			assert rep_dp.status == .found_violation && rep_dp.violations_found >= 1
			assert sc_dp.states.hashes.len == 2
		} else if c[0] == 14 {
			// EarlyFailIndep MUST preserve both failing states (x=0 and x=1).
			assert rep_dp.status == .found_violation && sc_dp.states.hashes.len == 2
		}

		if rep_dp.has_failing_trace {
			rr := replay_dpor_trace(&rep_dp.failing_trace, law_dpor_reset, law_dpor_probe,
				law_dpor_step, unsafe { nil }, voidptr(&sc_dp)) or {
				rep_ex.destroy()
				rep_dp.destroy()
				sc_ex.states.destroy()
				sc_dp.states.destroy()
				errors.destroy_error(err)
				assert false
				return
			}
			assert rr.status == rep_dp.failing_trace.terminal_status
		}

		rep_ex.destroy()
		rep_dp.destroy()
		sc_ex.states.destroy()
		sc_dp.states.destroy()
	}

	// Verify 3x4 independent (analytic 34,650 -> 1) and 3x4 partial (analytic 34,650 -> 6, 6 distinct states).
	mut g34_i := LawDporScenario{
		kind:          0
		ops_per_actor: 4
	}
	mut rep34_i := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     3
		max_steps:       12
		max_schedules:   64
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, law_dpor_reset, law_dpor_probe, law_dpor_step, unsafe { nil }, law_dpor_terminal,
		voidptr(&g34_i)) or {
		g34_i.states.destroy()
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep34_i.passed && rep34_i.schedules_run == 1 && g34_i.states.hashes.len == 1
	rep34_i.destroy()
	g34_i.states.destroy()

	mut g34_p := LawDporScenario{
		kind:          1
		ops_per_actor: 4
	}
	mut rep34_p := explore_dpor(DporConfig{
		seed:            seed
		actor_count:     3
		max_steps:       12
		max_schedules:   64
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 0
	}, law_dpor_reset, law_dpor_probe, law_dpor_step, unsafe { nil }, law_dpor_terminal,
		voidptr(&g34_p)) or {
		g34_p.states.destroy()
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep34_p.passed && rep34_p.schedules_run == 6 && g34_p.states.hashes.len == 6
	rep34_p.destroy()
	g34_p.states.destroy()
}
