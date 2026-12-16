module main

import base.clock
import base.errors
import check
import check.concurrent
import check.fault
import check.fuzz
import check.numerics
import kernels.random

fn gen_i64_bounded(mut rng random.Rng, _ int, _ voidptr) !i64 {
	return check.sample_i64(mut rng, 0, 200, check.edge_weighted_bias(200)!)
}

fn shrink_i64_zero(cur i64, attempt int, _ voidptr) ?i64 {
	return check.shrink_i64_toward(cur, 0, attempt)
}

fn prop_lt_50(v i64, _ voidptr) check.Verdict {
	if v >= 50 {
		return check.verdict_fail(1)
	}
	return check.verdict_pass()
}

fn ex_pair_comm_len(a []u8, b []u8, _ voidptr) check.Verdict {
	if a.len + b.len != b.len + a.len {
		return check.verdict_fail(1)
	}
	return check.verdict_pass()
}

fn ex_chunk_sum_invariant(input []u8, cuts []int, _ voidptr) check.Verdict {
	mut total := 0
	mut start := 0
	for c in cuts {
		total += c - start
		start = c
	}
	total += input.len - start
	return if total == input.len { check.verdict_pass() } else { check.verdict_fail(2) }
}

struct CounterState {
mut:
	val int
}

fn counter_init(_ check.Seed, _ voidptr) !(CounterState, CounterState) {
	return CounterState{}, CounterState{}
}

fn counter_gen(mut rng random.Rng, _ &CounterState, _ int, _ voidptr) !int {
	return int(check.sample_i64(mut rng, -2, 3, check.uniform_bias())!)
}

fn counter_step(mut model CounterState, mut sut CounterState, delta int, _ voidptr) check.StepResult {
	if model.val + delta < 0 || model.val + delta > 10 {
		return check.StepResult{
			outcome: .rejected
		}
	}
	model.val += delta
	sut.val += delta
	if model.val != sut.val {
		return check.StepResult{
			outcome:      .mismatch
			failure_code: 1
		}
	}
	return check.StepResult{
		outcome: .accepted
	}
}

fn counter_destroy(mut _ CounterState, mut _ CounterState, _ voidptr) {}

fn contains_bug_marker(input []u8) bool {
	if input.len < 4 {
		return false
	}
	for i := 0; i <= input.len - 4; i++ {
		if input[i] == u8(`B`) && input[i + 1] == u8(`U`) && input[i + 2] == u8(`G`)
			&& input[i + 3] == u8(`!`) {
			return true
		}
	}
	return false
}

fn fuzz_target(input []u8, _ voidptr) fuzz.TargetOutcome {
	if contains_bug_marker(input) {
		return fuzz.TargetOutcome{
			status:        .crash
			coverage_hash: 0xbad1
			error_code:    77
		}
	}
	if input.len >= 1 && input[0] == u8(`B`) {
		return fuzz.TargetOutcome{
			status:        .interesting
			coverage_hash: 0x1001
		}
	}
	return fuzz.TargetOutcome{
		status:        .ok
		coverage_hash: 0x1000
	}
}

fn reg_init(_ voidptr) int {
	return 0
}

fn reg_step(state int, input int, _ voidptr) (int, int, bool) {
	if input < 0 {
		return state, state, true
	}
	return input, state, true
}

fn reg_out_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn reg_state_hash(s int, _ voidptr) u64 {
	return u64(s)
}

fn reg_state_eq(a int, b int, _ voidptr) bool {
	return a == b
}

fn pct_actor_step(_ int, actor_step int, _ &clock.ManualClock, user_data voidptr) concurrent.ActorStepResult {
	mut counter := unsafe { &int(user_data) }
	unsafe {
		*counter += 1
	}
	if actor_step >= 1 {
		return concurrent.ActorStepResult{
			status:     .completed
			advance_ns: 10
		}
	}
	return concurrent.ActorStepResult{
		status:     .yielded
		advance_ns: 10
	}
}

fn pct_invariant(_ int, _ &clock.ManualClock, user_data voidptr) bool {
	counter := unsafe { &int(user_data) }
	return unsafe { *counter >= 0 }
}

fn ddmin_example_cb(cand []u8, _ voidptr) check.Verdict {
	mut stage := 0
	for b in cand {
		if stage == 0 && b == u8(`A`) {
			stage = 1
		} else if stage == 1 && b == u8(`B`) {
			return check.verdict_fail(72)
		}
	}
	return check.verdict_pass()
}

fn dpor_example_reset(_ check.Seed, _ voidptr) ! {}

fn dpor_example_step(actor int, step int, _ &clock.ManualClock, _ voidptr) concurrent.DporStepResult {
	st := if step >= 2 {
		concurrent.ActorStepStatus.completed
	} else {
		concurrent.ActorStepStatus.yielded
	}
	return concurrent.dpor_step_access(st, u64(actor + 1), .write)
}

fn meta_negate(x f64, _ voidptr) !f64 {
	return -x
}

fn meta_double(x f64, _ voidptr) !f64 {
	return x * 2.0
}

fn run_check_surface(seed check.Seed) ! {
	mut seed_buf := []u8{len: check.seed_text_max_len}
	defer {
		unsafe { seed_buf.free() }
	}
	n := seed.format_hex_into(mut seed_buf)!
	parsed := check.parse_seed(unsafe { tos(seed_buf.data, n) })!
	assert parsed == seed

	gen := check.new_gen[i64](gen_i64_bounded, unsafe { nil })!
	sh := check.new_shrinker[i64](shrink_i64_zero, unsafe { nil })!
	mut prop_rep := check.run_property[i64](check.PropertyConfig{
		seed:                seed
		cases:               64
		max_discards:        8
		min_size:            0
		max_size:            32
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    32
		max_shrink_attempts: 256
		value_lifetime:      .value_pod
	}, gen, prop_lt_50, sh, unsafe { nil }, unsafe { nil })!
	defer {
		prop_rep.destroy()
	}
	assert !prop_rep.passed && prop_rep.counterexample == 50

	mut model_rep := check.run_model[CounterState, CounterState, int](check.ModelConfig{
		seed:                seed
		restarts:            4
		steps_per_run:       16
		min_accepted_steps:  4
		shrink_policy:       .disabled
		shrink_match:        .unset
		max_shrink_steps:    0
		max_shrink_attempts: 0
	}, counter_init, counter_gen, counter_step, counter_destroy, unsafe { nil })!
	defer {
		model_rep.destroy()
	}
	assert model_rep.passed

	mut ex_alpha := []u8{len: 2}
	ex_alpha[0] = u8(`a`)
	ex_alpha[1] = u8(`b`)
	defer {
		unsafe { ex_alpha.free() }
	}
	pair_cfg := check.ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     2
		max_cases:     64
		budget_policy: .require_complete
		order:         .by_total_len
	}
	mut pair_rep := check.run_exhaustive_pairs[u8](pair_cfg, ex_alpha, ex_pair_comm_len,
		unsafe { nil })!
	defer {
		pair_rep.destroy()
	}
	assert pair_rep.passed && pair_rep.cases_run == 49

	mut chunk_in := []u8{len: 5}
	for i in 0 .. 5 {
		chunk_in[i] = u8(`a` + i)
	}
	defer {
		unsafe { chunk_in.free() }
	}
	mut chunk_rep := check.run_exhaustive_chunk_splits[u8](check.ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     16
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}, chunk_in, ex_chunk_sum_invariant, unsafe { nil })!
	defer {
		chunk_rep.destroy()
	}
	assert chunk_rep.passed && chunk_rep.cases_run == 11

	mut dd_in := []u8{len: 32, init: u8(`.`)}
	dd_in[4] = u8(`A`)
	dd_in[25] = u8(`B`)
	defer {
		unsafe { dd_in.free() }
	}
	mut dd_rep := check.ddmin_bytes(dd_in, check.DdminConfig{
		max_evals:         128
		max_steps:         64
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 64
		max_cache_bytes:   4096
	}, ddmin_example_cb, unsafe { nil })!
	defer {
		dd_rep.destroy()
	}
	assert dd_rep.is_one_minimal && dd_rep.minimized_len == 2
	C.printf(c'check: seed round-trip ok, shrunk=%lld, model_accepted=%llu, exhaustive_pairs=%llu, chunk_splits=%llu, ddmin_len=%lld\n',
		prop_rep.counterexample, model_rep.accepted_steps, pair_rep.cases_run, chunk_rep.cases_run,
		i64(dd_rep.minimized_len))
}

fn run_fuzz_surface(seed check.Seed) ! {
	target := fuzz.new_target(fuzz.TargetConfig{
		target_id:       1
		target_version:  1
		max_input_bytes: 64
		func:            fuzz_target
	})!
	mut corpus := fuzz.new_corpus(fuzz.CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     16
		max_input_bytes: 64
		max_total_bytes: 1024
		dedup_policy:    .by_coverage_and_content
	})!
	mut seed_input := []u8{len: 8}
	seed_input[0] = u8(`A`)
	seed_input[1] = u8(`A`)
	seed_input[2] = u8(`B`)
	seed_input[3] = u8(`U`)
	seed_input[4] = u8(`G`)
	seed_input[5] = u8(`!`)
	seed_input[6] = u8(`Z`)
	seed_input[7] = u8(`Z`)
	if added := corpus.add(seed_input, 0x1000, seed) {
		assert added
	} else {
		unsafe { seed_input.free() }
		corpus.destroy()
		return err
	}
	unsafe { seed_input.free() }

	mut rep := fuzz.run(target, mut corpus, fuzz.RunConfig{
		seed:                   seed
		max_iterations:         64
		max_mutations_per_step: 1
		minimize_policy:        .enabled
		minimize:               fuzz.MinimizeConfig{
			max_steps:    32
			max_attempts: 256
			crash_match:  .exact_error_code
		}
		crash_stop_policy:      .stop_on_first
	}) or {
		corpus.destroy()
		return err
	}
	corpus.destroy()
	assert rep.has_crash && rep.minimized_crash_len == 4

	enc_sz := rep.crash_case.encoded_size() or {
		rep.destroy()
		return err
	}
	mut frame := []u8{len: enc_sz}
	written := rep.crash_case.encode_into(mut frame) or {
		unsafe { frame.free() }
		rep.destroy()
		return err
	}
	mut decoded := fuzz.decode_case(frame[..written], 64) or {
		unsafe { frame.free() }
		rep.destroy()
		return err
	}
	unsafe { frame.free() }
	assert decoded.len() == 4 && decoded.crash_error_code() == 77
	C.printf(c'fuzz: crash_len=%d->%d, frame_bytes=%d\n', rep.original_crash_len, rep.minimized_crash_len,
		written)
	decoded.destroy()
	rep.destroy()
}

fn run_fault_surface(seed check.Seed, wall clock.Timestamp) ! {
	mut mclk := clock.new_manual_clock(wall, 1000)!
	defer {
		mclk.destroy()
	}
	mut inj := fault.seeded(fault.PlanConfig{
		seed:                 seed
		max_points:           4
		max_rules:            4
		max_trace:            8
		unknown_point_policy: .pass_through
		clock:                mclk.monotonic_source()!
	})!
	defer {
		inj.destroy()
	}
	inj.fail_next('io.write', fault.fail_error(50001, .unavailable)!)!
	inj.fail_next('io.read', fault.fail_delay(250)!)!

	f_err, hit_err := inj.check('io.write')!
	assert hit_err && f_err.error_code == 50001
	f_del, hit_del := inj.check('io.read')!
	assert hit_del && f_del.delay_ns == 250
	mclk.advance(i64(f_del.delay_ns))!

	rep := inj.report()!
	assert rep.total_checks == 2 && rep.total_injected == 2
	C.printf(c'fault: checks=%llu, injected=%llu, mono_ns=%llu\n', rep.total_checks,
		rep.total_injected, mclk.monotonic_now_ns())
}

fn run_concurrent_surface(seed check.Seed, wall clock.Timestamp) ! {
	mut hist := concurrent.new_history[int, int](concurrent.HistoryConfig{
		max_ops:        8
		timestamp_mode: .sequence_counter
	})!
	defer {
		hist.destroy()
	}
	h0 := hist.record_invoke(0, 7)!
	h1 := hist.record_invoke(1, -1)!
	hist.record_return(h0, 0)!
	h2 := hist.record_invoke(0, -1)!
	hist.record_return(h1, 7)!
	hist.record_return(h2, 7)!

	model := concurrent.Model[int, int, int]{
		init_fn:    reg_init
		step_fn:    reg_step
		output_eq:  reg_out_eq
		state_hash: reg_state_hash
		state_eq:   reg_state_eq
	}
	mut lin_rep := concurrent.check_linearizability[int, int, int](&hist, model, concurrent.CheckConfig{
		max_search_steps: 256
		boundary_order:   .strict_before_only
		pending_policy:   .reject_incomplete
		memo_policy:      .exact_hash_and_eq
		max_memo_entries: 64
	})!
	defer {
		lin_rep.destroy()
	}
	assert lin_rep.linearizable

	mut pct_count := 0
	mut sched_rep := concurrent.run_schedule(concurrent.ScheduleConfig{
		seed:            seed
		policy:          .pct_bug_depth
		actor_count:     2
		max_steps:       8
		bug_depth:       2
		initial_wall:    wall
		initial_mono_ns: 1000
	}, pct_actor_step, pct_invariant, &pct_count)!
	defer {
		sched_rep.destroy()
	}
	assert sched_rep.passed

	mut replay_count := 0
	mut replay_rep := concurrent.replay_schedule(&sched_rep.schedule, pct_actor_step,
		pct_invariant, &replay_count)!
	defer {
		replay_rep.destroy()
	}
	assert replay_rep.passed && replay_rep.steps_run == sched_rep.steps_run

	mut dpor_rep := concurrent.explore_dpor(concurrent.DporConfig{
		seed:            seed
		actor_count:     3
		max_steps:       9
		max_schedules:   64
		reduction:       .dpor_sleep_sets
		stop_policy:     .explore_all
		initial_wall:    wall
		initial_mono_ns: 1000
	}, dpor_example_reset, concurrent.dpor_always_enabled, dpor_example_step, unsafe { nil },
		unsafe { nil }, unsafe { nil })!
	defer {
		dpor_rep.destroy()
	}
	assert dpor_rep.passed && dpor_rep.schedules_run == 1
	C.printf(c'concurrent: linearizable=%d, pct_steps=%d, replay_ok=1, dpor_schedules=%lld\n',
		int(lin_rep.linearizable), sched_rep.steps_run, i64(dpor_rep.schedules_run))
}

fn run_numerics_surface() ! {
	tol := numerics.tol_abs_or_ulp(1e-12, 2)!
	cmp := numerics.compare(1.0, 1.0, tol, numerics.strict_ieee_mode())!
	assert cmp.passed && cmp.ulp.distance == 0

	mut cancel_vals := []f64{len: 3}
	defer {
		unsafe { cancel_vals.free() }
	}
	cancel_vals[0] = 1e16
	cancel_vals[1] = 1.0
	cancel_vals[2] = -1e16
	sum := numerics.oracle_sum_f64(cancel_vals, .propagate)!
	assert sum == 1.0

	mut meta_in := []f64{len: 3}
	defer {
		unsafe { meta_in.free() }
	}
	meta_in[0] = -3.5
	meta_in[1] = 0.0
	meta_in[2] = 4.25
	meta_rep := numerics.check_metamorphic_f64(meta_in, meta_negate, meta_double, .negated,
		tol, numerics.allow_nan_equal_mode(), unsafe { nil })!
	assert meta_rep.passed && meta_rep.passed_cases == 3
	C.printf(c'numerics: ulp=%llu, oracle_sum=%.1f, metamorphic=%d/%d\n', cmp.ulp.distance,
		sum, meta_rep.passed_cases, meta_rep.total_cases)
}

fn run() ! {
	seed := check.new_seed(42, 1, .xoshiro256ss_v1)!
	wall := clock.now_utc()
	run_check_surface(seed)!
	run_fuzz_surface(seed)!
	run_fault_surface(seed, wall)!
	run_concurrent_surface(seed, wall)!
	run_numerics_surface()!
}

fn main() {
	run() or {
		errors.destroy_error(err)
		eprintln('basic example failed')
		exit(1)
	}
}
