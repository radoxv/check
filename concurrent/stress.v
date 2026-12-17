module concurrent

import base.context as bctx
import base.errors
import check
import kernels.random
import memory
import sync
import tasks

pub type StressOpFn[I, O] = fn (mut ctx bctx.Context, worker_id int, op_index int, mut rng random.Rng, mut hist History[I, O], user_data voidptr) !

pub struct StressConfig {
pub:
	seed           check.Seed
	worker_count   int
	ops_per_worker int
	max_callbacks  int
	max_children   int
}

struct StressGate {
mut:
	mtx     &sync.Mutex     = unsafe { nil }
	sem     &sync.Semaphore = unsafe { nil }
	arrived int
	target  int
	opened  bool
	aborted bool
}

fn new_stress_gate(target int) &StressGate {
	return &StressGate{
		mtx:    sync.new_mutex()
		sem:    sync.new_semaphore()
		target: target
	}
}

fn (mut g StressGate) abort() {
	if g.mtx == unsafe { nil } {
		return
	}
	g.mtx.lock()
	already := g.aborted
	g.aborted = true
	n := g.target
	g.mtx.unlock()
	if !already {
		for _ in 0 .. n {
			g.sem.post()
		}
	}
}

fn (mut g StressGate) enter() bool {
	g.mtx.lock()
	if g.aborted {
		g.mtx.unlock()
		return false
	}
	g.arrived++
	if g.arrived == g.target {
		g.opened = true
		n := g.target
		g.mtx.unlock()
		for _ in 0 .. n - 1 {
			g.sem.post()
		}
		return true
	}
	g.mtx.unlock()
	g.sem.wait()
	g.mtx.lock()
	ok := !g.aborted
	g.mtx.unlock()
	return ok
}

fn (mut g StressGate) destroy() {
	if g.mtx != unsafe { nil } {
		g.mtx.destroy()
		unsafe { free(g.mtx) }
		g.mtx = unsafe { nil }
	}
	if g.sem != unsafe { nil } {
		g.sem.destroy()
		unsafe { free(g.sem) }
		g.sem = unsafe { nil }
	}
	unsafe { free(g) }
}

fn stress_cancel_cb(_ int, user_data voidptr) {
	if user_data == unsafe { nil } {
		return
	}
	mut gate := unsafe { &StressGate(user_data) }
	gate.abort()
}

struct StressWorkerState[I, O] {
	worker_id      int
	ops_per_worker int
	op_fn          StressOpFn[I, O] = unsafe { nil }
	user_data      voidptr
	hist           History[I, O]
	gate           &StressGate = unsafe { nil }
mut:
	rng random.Rng
}

fn stress_worker_entry[I, O](mut task_ctx bctx.Context, raw voidptr) ! {
	mut w := unsafe { &StressWorkerState[I, O](raw) }
	mut gate := w.gate
	mut reg := task_ctx.on_cancel(stress_cancel_cb, voidptr(gate)) or {
		gate.abort()
		return err
	}
	defer {
		reg.close()
	}
	task_ctx.check() or {
		gate.abort()
		return err
	}
	if !gate.enter() {
		return errors.new_literal(err_stress_failed, .conflict, 'stress start gate aborted')
	}
	mut hist := w.hist
	for op_idx := 0; op_idx < w.ops_per_worker; op_idx++ {
		task_ctx.check() or {
			gate.abort()
			return err
		}
		w.op_fn(mut task_ctx, w.worker_id, op_idx, mut w.rng, mut hist, w.user_data) or {
			gate.abort()
			return err
		}
	}
}

// run_stress executes concurrent workers via tasks.TaskGroup with an abort-safe start gate.
pub fn run_stress[I, O](mut parent_ctx bctx.Context, cfg StressConfig, op_fn StressOpFn[I, O], user_data voidptr) !History[I, O] {
	if !parent_ctx.is_initialized() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'uninitialized parent context')
	}
	if !cfg.seed.is_valid() || cfg.worker_count <= 0 || cfg.ops_per_worker <= 0
		|| cfg.max_callbacks <= 0 || cfg.max_children <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid stress configuration')
	}
	if op_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_spec, .invalid_input, 'nil stress op_fn')
	}
	if !memory.check_array_metadata_cap(cfg.worker_count, u64(sizeof(StressWorkerState[I, O]))) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'worker_count capacity overflow')
	}
	total_ops_u64 := memory.checked_mul_u64(u64(cfg.worker_count), u64(cfg.ops_per_worker)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'stress total_ops overflow')
	}
	if total_ops_u64 > u64(max_int) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'total stress ops overflow')
	}
	total_ops := int(total_ops_u64)

	mut hist := new_history[I, O](HistoryConfig{
		max_ops:        total_ops
		clock:          bctx.system_monotonic_source()
		timestamp_mode: .sequence_counter
	})!
	mut keep_hist := false
	defer {
		if !keep_hist {
			hist.destroy()
		}
	}

	mut gate := new_stress_gate(cfg.worker_count)
	defer {
		gate.destroy()
	}

	mut workers := []StressWorkerState[I, O]{cap: cfg.worker_count}
	defer {
		unsafe { workers.free() }
	}
	for i := 0; i < cfg.worker_count; i++ {
		w_seed := cfg.seed.derive(u64(i))!
		w_rng := w_seed.rng()!
		workers << StressWorkerState[I, O]{
			worker_id:      i
			ops_per_worker: cfg.ops_per_worker
			op_fn:          op_fn
			user_data:      user_data
			hist:           hist
			gate:           gate
			rng:            w_rng
		}
	}

	mut grp := tasks.new_group(mut parent_ctx, tasks.GroupConfig{
		max_tasks:       cfg.worker_count
		max_concurrency: cfg.worker_count
		max_errors:      cfg.worker_count
		error_policy:    .fail_fast
		max_callbacks:   cfg.max_callbacks
		max_children:    cfg.max_children
	})!
	defer {
		grp.destroy()
	}

	mut parent_reg := parent_ctx.on_cancel(stress_cancel_cb, voidptr(gate))!
	defer {
		parent_reg.close()
	}

	for i := 0; i < cfg.worker_count; i++ {
		grp.spawn(stress_worker_entry[I, O], voidptr(&workers[i])) or {
			gate.abort()
			return err
		}
	}

	rep := grp.wait(mut parent_ctx) or {
		gate.abort()
		if parent_ctx.cause_code() != 0 {
			errors.destroy_error(err)
			parent_ctx.check()!
		}
		if errors.code_of(err) == tasks.err_group_failed {
			errors.destroy_error(err)
			return errors.new_literal(err_stress_failed, .conflict, 'stress test failed')
		}
		return err
	}
	if parent_ctx.cause_code() != 0 {
		parent_ctx.check()!
	}
	if rep.succeeded != cfg.worker_count || rep.failed != 0 || rep.canceled != 0 {
		return errors.new_literal(err_stress_failed, .conflict, 'stress test failed')
	}

	keep_hist = true
	return hist
}
