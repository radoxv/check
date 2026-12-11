module fault

import base.clock
import base.context as bctx
import base.errors
import check
import time

fn expect_err(err IError, expected_code int, expected_cat errors.Code) {
	code := errors.code_of(err)
	cat := errors.category_of(err)
	errors.destroy_error(err)
	assert code == expected_code
	assert cat == expected_cat
}

fn make_seed(v u64) check.Seed {
	return check.seed_from_u64(v, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		panic('seed_from_u64 failed')
	}
}

fn make_manual_clock(mono_ns u64) clock.ManualClock {
	return clock.new_manual_clock(clock.now_utc(), mono_ns) or {
		errors.destroy_error(err)
		panic('new_manual_clock failed')
	}
}

fn make_cfg(seed_val u64, max_points int, max_rules int, max_trace int, policy UnknownPointPolicy, clk bctx.MonotonicClockRef) PlanConfig {
	return PlanConfig{
		seed:                 make_seed(seed_val)
		max_points:           max_points
		max_rules:            max_rules
		max_trace:            max_trace
		unknown_point_policy: policy
		clock:                clk
	}
}

fn test_zero_values_fail_closed() {
	mut fi := FaultInjector{}
	if _, _ := fi.check('io.read') {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	if _, _ := fi.check_id(PointId{}) {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	if _ := fi.report() {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	if _ := fi.reset() {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	mut trace_dst := []TraceEntry{len: 4}
	defer {
		unsafe { trace_dst.free() }
	}
	if _ := fi.copy_trace_into(mut trace_dst) {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	fi.destroy()
	fi.destroy()

	mut plan := FaultPlan{}
	if _ := plan.register_point('io.read') {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	if _ := new_injector(&plan) {
		assert false
	} else {
		expect_err(err, err_uninitialized, .invalid_input)
	}
	plan.destroy()
	plan.destroy()

	if _ := new_plan(PlanConfig{}) {
		assert false
	} else {
		expect_err(err, err_invalid_config, .invalid_input)
	}

	zname := PointName{}
	assert !zname.is_valid()
	assert zname.len() == 0
	assert !zname.equals_str('')
	mut nbuf := []u8{len: 8}
	defer {
		unsafe { nbuf.free() }
	}
	if _ := zname.copy_into(mut nbuf) {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}

	zid := PointId{}
	assert !zid.is_valid()
	assert zid.index() == -1

	zcap := TriggerCap{}
	if _ := zcap.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_rule, .invalid_input)
	}

	zfail := Failure{}
	assert !zfail.is_error_kind()
	if _ := zfail.validate() {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := zfail.raise() {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
}

fn test_point_name_and_foreign_point_id() {
	if _ := new_point_name('') {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}
	if _ := new_point_name('bad point name!') {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}
	too_long := 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
	if _ := new_point_name(too_long) {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}

	pname := new_point_name('io.read_block:0-aZ') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert pname.is_valid()
	assert pname.len() == 18
	assert pname.equals_str('io.read_block:0-aZ')
	assert !pname.equals_str('io.read_block:0-aY')

	mut small := []u8{len: 4}
	defer {
		unsafe { small.free() }
	}
	if _ := pname.copy_into(mut small) {
		assert false
	} else {
		expect_err(err, err_buffer_too_small, .invalid_input)
	}

	mut exact := []u8{len: 18}
	defer {
		unsafe { exact.free() }
	}
	written := pname.copy_into(mut exact) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert written == 18

	mut mc := make_manual_clock(100)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi_a := seeded(make_cfg(1, 4, 4, 8, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi_a.destroy()
	}
	mut fi_b := seeded(make_cfg(2, 4, 4, 8, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi_b.destroy()
	}

	id_a := fi_a.register_point('io.read') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert id_a.is_valid()
	assert id_a.index() == 0

	if _, _ := fi_b.check_id(id_a) {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}
	if _, _ := fi_a.check_id(PointId{}) {
		assert false
	} else {
		expect_err(err, err_invalid_point, .invalid_input)
	}

	looked_up := fi_a.point_id('io.read') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert looked_up.index() == id_a.index()
	_, hit := fi_a.check_id(looked_up) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !hit
}

fn test_trigger_cap_and_failure_raise() {
	if _ := cap_times(0) {
		assert false
	} else {
		expect_err(err, err_invalid_rule, .invalid_input)
	}
	c1 := cap_times(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c1.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}
	cu := cap_unlimited()
	cu.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}

	if _ := fail_error(0, .unavailable) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := fail_error(err_invalid_failure, .unavailable) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := fail_error(50001, .unknown) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := fail_partial_io(-1) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := fail_corrupt(0) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
	if _ := fail_delay(0) {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}

	fe := fail_error(50001, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert fe.is_error_kind()
	if _ := fe.raise() {
		assert false
	} else {
		expect_err(err, 50001, .unavailable)
	}

	ft := fail_timeout(50002) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ft.is_error_kind()
	if _ := ft.raise() {
		assert false
	} else {
		expect_err(err, 50002, .timeout)
	}

	fo := fail_oom(50003) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert fo.is_error_kind()
	if _ := fo.raise() {
		assert false
	} else {
		expect_err(err, 50003, .limit_exceeded)
	}

	fp := fail_partial_io(4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !fp.is_error_kind()
	if _ := fp.raise() {
		assert false
	} else {
		expect_err(err, err_invalid_failure, .invalid_input)
	}
}

fn test_fail_next_and_fail_after_and_every_and_always() {
	mut mc := make_manual_clock(1000)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi := seeded(make_cfg(7, 8, 16, 32, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi.destroy()
	}

	ferr := fail_error(50001, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_next('io.write', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	f0, h0 := fi.check('io.write') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert h0
	assert f0.error_code == 50001
	_, h1 := fi.check('io.write') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !h1

	// fail_after(skip=2, count=2) over 6 checks -> 0,0,1,1,0,0
	fi.fail_after('io.after', 2, 2, ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut pattern := [6]bool{}
	for i in 0 .. 6 {
		_, hit := fi.check('io.after') or {
			errors.destroy_error(err)
			assert false
			return
		}
		pattern[i] = hit
	}
	assert !pattern[0] && !pattern[1] && pattern[2] && pattern[3] && !pattern[4] && !pattern[5]

	// fail_every(period=3, offset=1, cap=2) over 8 checks -> hits at 1 and 4, then capped
	cap2 := cap_times(2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_every('io.every', 3, 1, cap2, ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut every_hits := 0
	for i in 0 .. 8 {
		_, hit := fi.check('io.every') or {
			errors.destroy_error(err)
			assert false
			return
		}
		if hit {
			assert i == 1 || i == 4
			every_hits++
		}
	}
	assert every_hits == 2

	// clear_rules removes rules for point
	fi.clear_rules('io.every') or {
		errors.destroy_error(err)
		assert false
		return
	}
	_, after_clear := fi.check('io.every') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !after_clear
}

fn test_unknown_point_policies_and_manual_clock() {
	mut mc := make_manual_clock(1000)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}

	// reject_unknown must fail closed atomically
	mut fi_rej := seeded(make_cfg(11, 4, 4, 8, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi_rej.destroy()
	}
	if _, _ := fi_rej.check('net.dial') {
		assert false
	} else {
		expect_err(err, err_unknown_point, .not_found)
	}
	rep_rej := fi_rej.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_rej.total_checks == 0
	assert rep_rej.unknown_hits == 0
	assert rep_rej.trace_recorded == 0

	// pass_through records hit without auto-registering point
	mut fi_pt := seeded(make_cfg(11, 4, 4, 8, .pass_through, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi_pt.destroy()
	}
	_, pt_hit := fi_pt.check('net.dial') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !pt_hit
	rep_pt := fi_pt.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_pt.total_checks == 1
	assert rep_pt.unknown_hits == 1
	assert rep_pt.point_count == 0
	assert rep_pt.trace_recorded == 1

	// ManualClock delay + trace timestamps
	fdelay := fail_delay(5000) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi_pt.fail_next('io.delay', fdelay) or {
		errors.destroy_error(err)
		assert false
		return
	}
	d_fail, d_hit := fi_pt.check('io.delay') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d_hit
	assert d_fail.delay_ns == 5000
	mc.advance(time.Duration(d_fail.delay_ns)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	_, _ = fi_pt.check('io.delay') or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut entries := []TraceEntry{len: 3}
	defer {
		unsafe { entries.free() }
	}
	copied := fi_pt.copy_trace_into(mut entries) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert copied == 3
	assert entries[1].timestamp_ns == 1000
	assert entries[2].timestamp_ns == 6000
}

fn test_plan_isolation_and_atomic_limits() {
	mut mc := make_manual_clock(0)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut plan := new_plan(make_cfg(99, 1, 1, 2, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	ferr := fail_error(50010, .unavailable) or {
		errors.destroy_error(err)
		plan.destroy()
		assert false
		return
	}
	plan.fail_next('disk.sync', ferr) or {
		errors.destroy_error(err)
		plan.destroy()
		assert false
		return
	}

	// Rule limit exceeded must be atomic (does not register second point)
	if _ := plan.fail_next('disk.read', ferr) {
		plan.destroy()
		assert false
	} else {
		expect_err(err, err_rule_limit_exceeded, .limit_exceeded)
	}

	mut fi := new_injector(&plan) or {
		errors.destroy_error(err)
		plan.destroy()
		assert false
		return
	}
	defer {
		fi.destroy()
	}
	// Destroying plan after new_injector must not affect fi
	plan.destroy()

	if _ := fi.fail_next('disk.sync', ferr) {
		assert false
	} else {
		expect_err(err, err_rule_limit_exceeded, .limit_exceeded)
	}
	rep := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.point_count == 1
	assert rep.rule_count == 1

	_, hit := fi.check('disk.sync') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert hit
}

struct StressArg {
mut:
	fi    &FaultInjector = unsafe { nil }
	count int
	ok    bool
}

fn stress_worker(arg_in &StressArg) {
	mut arg := unsafe { &StressArg(arg_in) }
	for _ in 0 .. arg.count {
		_, _ = arg.fi.check('shared.pt') or {
			errors.destroy_error(err)
			arg.ok = false
			return
		}
	}
	arg.ok = true
}

fn test_multithreaded_stress() {
	mut mc := make_manual_clock(500)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi_tmp := seeded(make_cfg(42, 4, 4, 64, .reject_unknown, clk)) or {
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
	ferr := fail_error(50020, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_every('shared.pt', 5, 0, cap_unlimited(), ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut args := []StressArg{len: 4}
	defer {
		unsafe { args.free() }
	}
	for i in 0 .. 4 {
		args[i] = StressArg{
			fi:    fi
			count: 50
		}
	}
	mut threads := []thread{cap: 4}
	defer {
		unsafe { threads.free() }
	}
	for i in 0 .. 4 {
		threads << spawn stress_worker(unsafe { &args[i] })
	}
	for i in 0 .. threads.len {
		threads[i].wait()
		assert args[i].ok
	}

	rep := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.total_checks == 200
	assert rep.total_injected == 40
	assert rep.trace_recorded == 64
	assert rep.trace_dropped == 136
}

struct ReentrantClockCtx {
mut:
	fi    &FaultInjector = unsafe { nil }
	calls u64
}

fn reentrant_clock_now(user_data voidptr) u64 {
	mut ctx := unsafe { &ReentrantClockCtx(user_data) }
	ctx.calls++
	if ctx.fi != unsafe { nil } {
		_ = ctx.fi.report() or {
			errors.destroy_error(err)
			return 0
		}
	}
	return 1000 + ctx.calls * 10
}

fn test_reentrant_clock_callback_no_deadlock() {
	mut ctx := ReentrantClockCtx{}
	clk := bctx.new_monotonic_source(reentrant_clock_now, unsafe { voidptr(&ctx) }, 1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi_tmp := seeded(make_cfg(13, 4, 4, 8, .pass_through, clk)) or {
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
	ctx.fi = fi

	ferr := fail_error(50030, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}
	pid := fi.register_point('io.reentrant') or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_next('io.reentrant', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}

	f0, h0 := fi.check('io.reentrant') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert h0
	assert f0.error_code == 50030

	_, h1 := fi.check_id(pid) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !h1

	_, h2 := fi.check('unknown.reentrant') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !h2

	assert ctx.calls == 3
	rep := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.total_checks == 3
	assert rep.total_injected == 1
	assert rep.unknown_hits == 1
}

fn test_clear_rules_reclaims_slots() {
	mut mc := make_manual_clock(200)
	defer {
		mc.destroy()
	}
	clk := mc.monotonic_source() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut fi := seeded(make_cfg(21, 2, 2, 8, .reject_unknown, clk)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		fi.destroy()
	}
	ferr := fail_error(50040, .unavailable) or {
		errors.destroy_error(err)
		assert false
		return
	}

	fi.fail_next('io.read', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	fi.fail_next('io.read', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := fi.fail_next('io.read', ferr) {
		assert false
	} else {
		expect_err(err, err_rule_limit_exceeded, .limit_exceeded)
	}

	for _ in 0 .. 2 {
		_, hit := fi.check('io.read') or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert hit
	}

	// Fired rules remain registered until clear_rules() is called.
	rep_before := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_before.rule_count == 2
	if _ := fi.fail_next('io.read', ferr) {
		assert false
	} else {
		expect_err(err, err_rule_limit_exceeded, .limit_exceeded)
	}

	fi.clear_rules('io.read') or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_after := fi.report() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_after.rule_count == 0

	fi.fail_next('io.read', ferr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	_, hit_after := fi.check('io.read') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert hit_after
}
