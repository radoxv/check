module fault

import base.clock
import base.context as bctx
import base.errors
import check
import time

fn law_seed(v u64) check.Seed {
	return check.seed_from_u64(v, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		panic('seed_from_u64 failed')
	}
}

fn law_clock(mono_ns u64) clock.ManualClock {
	return clock.new_manual_clock(clock.now_utc(), mono_ns) or {
		errors.destroy_error(err)
		panic('new_manual_clock failed')
	}
}

fn law_cfg(seed_val u64, max_points int, max_rules int, max_trace int, policy UnknownPointPolicy, clk bctx.MonotonicClockRef) PlanConfig {
	return PlanConfig{
		seed:                 law_seed(seed_val)
		max_points:           max_points
		max_rules:            max_rules
		max_trace:            max_trace
		unknown_point_policy: policy
		clock:                clk
	}
}

fn test_law_exact_seeded_replay() {
	mut mc1 := law_clock(1000)
	defer {
		mc1.destroy()
	}
	mut mc2 := law_clock(1000)
	defer {
		mc2.destroy()
	}
	clk1 := mc1.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	clk2 := mc2.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut plan := new_plan(law_cfg(55, 4, 4, 64, .pass_through, clk1)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		plan.destroy()
	}
	ferr := fail_error(50001, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	plan.fail_probabilistic('net.send', 500, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut fi1 := new_injector(&plan) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi1.destroy()
	}

	mut plan2 := new_plan(law_cfg(55, 4, 4, 64, .pass_through, clk2)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		plan2.destroy()
	}
	plan2.fail_probabilistic('net.send', 500, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi2 := new_injector(&plan2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi2.destroy()
	}

	mut t1 := []TraceEntry{len: 32}
	mut t2 := []TraceEntry{len: 32}
	mut t3 := []TraceEntry{len: 32}
	defer {
		unsafe {
			t1.free()
			t2.free()
			t3.free()
		}
	}

	for i in 0 .. 32 {
		pt := if i % 5 == 0 { 'unknown.pt' } else { 'net.send' }
		f1, h1 := fi1.check(pt) or {
			errors.destroy_error(err)
			assert false
			return
		}
		f2, h2 := fi2.check(pt) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert h1 == h2
		assert f1 == f2
		mc1.advance(time.Duration(10)) or {
			errors.destroy_error(err)
			assert false
			return
		}
		mc2.advance(time.Duration(10)) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}

	n1 := fi1.copy_trace_into(mut t1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	n2 := fi2.copy_trace_into(mut t2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n1 == 32 && n2 == 32
	for i in 0 .. 32 {
		assert t1[i] == t2[i]
	}

	// Reset fi1 and replay with reset clock schedule
	fi1.reset() or {
		errors.destroy_error(err)
		assert false
		return
	}
	for i in 0 .. 32 {
		pt := if i % 5 == 0 { 'unknown.pt' } else { 'net.send' }
		_, _ = fi1.check(pt) or {
			errors.destroy_error(err)
			assert false
			return
		}
		mc1.advance(time.Duration(10)) or {
			errors.destroy_error(err)
			assert false
			return
		}
	}
	n3 := fi1.copy_trace_into(mut t3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n3 == 32
	for i in 0 .. 32 {
		assert t3[i].seq == t1[i].seq
		assert t3[i].injected == t1[i].injected
		assert t3[i].failure == t1[i].failure
		assert t3[i].hit_index == t1[i].hit_index
	}
}

fn test_law_arithmetic_trigger_oracles_and_binomial_bounds() {
	mut mc := law_clock(0)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi := seeded(law_cfg(1234, 8, 8, 64, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi.destroy()
	}

	ferr := fail_error(50005, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_next('p.once', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_after('p.after', 3, 4, ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_every('p.every', 4, 2, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_probabilistic('p.prob', 300, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	for hit in u64(0) .. 20 {
		_, h_once := fi.check('p.once') or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert h_once == (hit == 0)

		_, h_after := fi.check('p.after') or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert h_after == (hit >= 3 && hit < 7)

		_, h_every := fi.check('p.every') or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert h_every == (hit % 4 == 2)
	}

	mut prob_hits := 0
	for _ in 0 .. 400 {
		_, h := fi.check('p.prob') or {
			errors.destroy_error(err)
			assert false
			return
		}
		if h {
			prob_hits++
		}
	}
	// Expected ~120 out of 400 (30%); wide deterministic sanity band [70, 170]
	assert prob_hits >= 70 && prob_hits <= 170
}

fn test_law_trace_and_counter_conservation() {
	mut mc := law_clock(10)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi := seeded(law_cfg(77, 4, 4, 10, .pass_through, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi.destroy()
	}
	ferr := fail_error(50007, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_every('known.pt', 2, 0, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut observed_hits := u64(0)
	mut committed := u64(0)
	for i in 0 .. 25 {
		pt := if i % 3 == 0 { 'ghost.pt' } else { 'known.pt' }
		_, hit := fi.check(pt) or {
			errors.destroy_error(err)
			assert false
			return
		}
		committed++
		if hit {
			observed_hits++
		}
	}
	rep := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.total_checks == committed
	assert rep.total_injected == observed_hits
	assert rep.trace_recorded == 10
	assert u64(rep.trace_recorded) + rep.trace_dropped == rep.total_checks
}

struct LawWorkerArg {
mut:
	fi       &FaultInjector = unsafe { nil }
	checks   int
	injected u64
	ok       bool
}

fn law_worker(arg_in &LawWorkerArg) {
	mut arg := unsafe { &LawWorkerArg(arg_in) }
	mut inj := u64(0)
	for _ in 0 .. arg.checks {
		_, hit := arg.fi.check('tsan.pt') or {
			errors.destroy_error(err)
			arg.ok = false
			return
		}
		if hit {
			inj++
		}
	}
	arg.injected = inj
	arg.ok = true
}

fn test_law_concurrent_sequence_monotonicity_and_conservation() {
	mut mc := law_clock(0)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	total_workers := 4
	checks_per_worker := 60
	total_expected := total_workers * checks_per_worker

	fi_tmp := seeded(law_cfg(909, 4, 4, total_expected, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi := &FaultInjector{}
	unsafe {
		*fi = fi_tmp
	}
	defer {
		fi.destroy()
		unsafe { free(fi) }
	}
	ferr := fail_error(50099, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_probabilistic('tsan.pt', 250, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut args := []LawWorkerArg{len: total_workers}
	defer {
		unsafe { args.free() }
	}
	for i in 0 .. total_workers {
		args[i] = LawWorkerArg{
			fi:     fi
			checks: checks_per_worker
		}
	}
	mut threads := []thread{cap: total_workers}
	defer {
		unsafe { threads.free() }
	}
	for i in 0 .. total_workers {
		threads << spawn law_worker(unsafe { &args[i] })
	}
	mut sum_injected := u64(0)
	for i in 0 .. threads.len {
		threads[i].wait()
		assert args[i].ok
		sum_injected += args[i].injected
	}

	rep := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.total_checks == u64(total_expected)
	assert rep.total_injected == sum_injected
	assert rep.trace_recorded == total_expected
	assert rep.trace_dropped == 0

	mut entries := []TraceEntry{len: total_expected}
	defer {
		unsafe { entries.free() }
	}
	n := fi.copy_trace_into(mut entries) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n == total_expected
	for i in 0 .. n {
		assert entries[i].seq == u64(i + 1)
	}
}
