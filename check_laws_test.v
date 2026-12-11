module check

import base.errors
import kernels.random
import math

fn test_golden_seed_vectors_and_split_disjoint() {
	// Pinned golden hex token and first draws for pcg32_v1 and xoshiro256ss_v1
	s_xosh := parse_seed('xoshiro256ss_v1:000000000000002a:0000000000000007') or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut buf := []u8{len: seed_text_max_len}
	defer {
		unsafe { buf.free() }
	}
	n_x := s_xosh.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	s_x_str := buf[..n_x].bytestr()
	assert s_x_str == 'xoshiro256ss_v1:000000000000002a:0000000000000007'
	unsafe { s_x_str.free() }

	mut rx1 := s_xosh.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rx2 := s_xosh.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	dx1 := rx1.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}
	dx2 := rx2.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert dx1 == u64(0x550fdc7b78596512)
	assert dx1 == dx2

	s_pcg := new_seed(42, 7, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	n_p := s_pcg.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	s_p_str := buf[..n_p].bytestr()
	assert s_p_str == 'pcg32_v1:000000000000002a:0000000000000007'
	unsafe { s_p_str.free() }

	mut rpcg := s_pcg.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (rpcg.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0x7499da3f3c421650)

	// split() vs derive(i) pinned golden tokens, first draws, and non-aliasing
	left, right := s_xosh.split() or {
		errors.destroy_error(err)
		assert false
		return
	}
	n_l := left.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	l_str := buf[..n_l].bytestr()
	assert l_str == 'xoshiro256ss_v1:7401955ed3a0cabf:4f3be751de6e7b81'
	unsafe { l_str.free() }
	mut r_left := left.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (r_left.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0xa3c8a6e96a8e05cc)

	n_r := right.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_str := buf[..n_r].bytestr()
	assert r_str == 'xoshiro256ss_v1:048b8068cd57f8a5:c12fdbc4ddd4eef4'
	unsafe { r_str.free() }
	mut r_right := right.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (r_right.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0xa421fb208749fe83)

	d0 := s_xosh.derive(0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	n_d0 := d0.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	d0_str := buf[..n_d0].bytestr()
	assert d0_str == 'xoshiro256ss_v1:8eab90bd78ae6cd4:9900be722e604516'
	unsafe { d0_str.free() }
	mut r_d0 := d0.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (r_d0.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0xc133c9b4ecb49925)

	d1 := s_xosh.derive(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	n_d1 := d1.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	d1_str := buf[..n_d1].bytestr()
	assert d1_str == 'xoshiro256ss_v1:b5179010cdfe2f70:a2cabb2d80c94ed4'
	unsafe { d1_str.free() }
	mut r_d1 := d1.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (r_d1.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0x49ab5704b3362561)

	assert left.lo() != right.lo() || left.hi() != right.hi()
	for i in 0 .. 100 {
		d := s_xosh.derive(u64(i)) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert !(d.lo() == left.lo() && d.hi() == left.hi())
		assert !(d.lo() == right.lo() && d.hi() == right.hi())
	}
}

fn test_pcg_bit63_equivalence_and_xoshiro_distinctness() {
	hi_a := u64(7)
	hi_b := hi_a ^ (u64(1) << 63)

	p_a := new_seed(42, hi_a, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	p_b := new_seed(42, hi_b, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rp_a := p_a.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rp_b := p_b.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	for _ in 0 .. 8 {
		va := rp_a.next_u64() or {
			errors.destroy_error(err)
			assert false
			return
		}
		vb := rp_b.next_u64() or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert va == vb
	}

	x_a := new_seed(42, hi_a, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	x_b := new_seed(42, hi_b, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rx_a := x_a.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rx_b := x_b.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (rx_a.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) != (rx_b.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	})
}

fn test_unbiased_full_span_and_singletons() {
	s := seed_from_u64(1337, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rng := s.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	// Extreme singletons
	assert (sample_i64(mut rng, min_i64, min_i64, uniform_bias()) or {
		errors.destroy_error(err)
		assert false
		return
	}) == min_i64
	assert (sample_i64(mut rng, max_i64, max_i64, uniform_bias()) or {
		errors.destroy_error(err)
		assert false
		return
	}) == max_i64
	assert (sample_u64(mut rng, max_u64, max_u64, uniform_bias()) or {
		errors.destroy_error(err)
		assert false
		return
	}) == max_u64

	// Full span [min_i64, max_i64] and [0, max_u64]
	mut neg_seen := false
	mut pos_seen := false
	for _ in 0 .. 100 {
		v := sample_i64(mut rng, min_i64, max_i64, uniform_bias()) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if v < 0 {
			neg_seen = true
		} else {
			pos_seen = true
		}
	}
	assert neg_seen && pos_seen

	// Rejection-sampling boundary near 2^63 + 1
	bound_hi := (u64(1) << 63) + 1
	for _ in 0 .. 200 {
		v := sample_u64(mut rng, 0, bound_hi, uniform_bias()) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert v <= bound_hi
	}

	// Known Lemire rejection vector (seed=4 triggers rejection on 1st draw, accepts on 2nd)
	s_lem := seed_from_u64(4, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut r_lem := s_lem.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	lem_val := sample_u64(mut r_lem, 0, bound_hi, uniform_bias()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert lem_val == u64(0x74ad06bfec60c197)
	assert (r_lem.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == u64(0x71807ff81a0c627e)

	// Chi-squared uniformity test (k = 7, N = 7000, chi2 < 22.46)
	mut buckets := [7]int{}
	for _ in 0 .. 7000 {
		v := sample_i64(mut rng, -3, 3, uniform_bias()) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert v >= -3 && v <= 3
		buckets[int(v + 3)]++
	}
	mut chi2 := 0.0
	for c in buckets {
		diff := f64(c) - 1000.0
		chi2 += (diff * diff) / 1000.0
	}
	assert chi2 < 22.46

	// Edge-weighted mixture stays within bounds and exceeds uniform edge baseline significantly
	eb := edge_weighted_bias(300) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut edge_hits_i := 0
	for _ in 0 .. 2000 {
		v := sample_i64(mut rng, -1000, 1000, eb) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert v >= -1000 && v <= 1000
		if v == -1000 || v == -999 || v == -1 || v == 0 || v == 1 || v == 999 || v == 1000 {
			edge_hits_i++
		}
	}
	assert edge_hits_i > 400

	mut edge_hits_u := 0
	for _ in 0 .. 2000 {
		v := sample_u64(mut rng, 0, 2000, eb) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert v <= 2000
		if v == 0 || v == 1 || v == 1999 || v == 2000 {
			edge_hits_u++
		}
	}
	assert edge_hits_u > 400
}

fn test_shrink_strict_progress_and_termination() {
	// i64 including min_i64
	mut cur_i := min_i64
	for _ in 0 .. 100 {
		mut a := 0
		mut moved := false
		for {
			cand := shrink_i64_toward(cur_i, 0, a) or { break }
			d_cand := if cand > 0 { u64(cand) } else { u64(0) - u64(cand) }
			d_cur := if cur_i > 0 { u64(cur_i) } else { u64(0) - u64(cur_i) }
			assert d_cand < d_cur
			cur_i = cand
			moved = true
			break
		}
		if !moved {
			break
		}
	}
	assert cur_i == 0

	// u64 including max_u64
	mut cur_u := max_u64
	for _ in 0 .. 100 {
		cand := shrink_u64_toward(cur_u, 0, 0) or { break }
		assert cand < cur_u
		cur_u = cand
	}
	assert cur_u == 0

	// f64 non-finite target rejected
	assert shrink_f64_toward(1.0, math.nan(), 0) == none
	assert shrink_f64_toward(1.0, math.inf(1), 0) == none

	// f64 NaN -> +Inf -> +max_f64 -> 0.0
	c_nan := shrink_f64_toward(math.nan(), 0.0, 1) or {
		assert false
		return
	}
	assert math.is_inf(c_nan, 1)
	c_inf := shrink_f64_toward(math.inf(-1), 0.0, 1) or {
		assert false
		return
	}
	assert c_inf == -math.max_f64
	c_neg0 := shrink_f64_toward(math.f64_from_bits(u64(0x8000000000000000)), 0.0, 0) or {
		assert false
		return
	}
	assert math.f64_bits(c_neg0) == 0
	assert shrink_f64_toward(math.f64_from_bits(u64(0x8000000000000000)), 0.0, 1) == none
	assert shrink_f64_toward(0.0, 0.0, 0) == none

	// Bidirectional +0.0 -> -0.0 and termination
	neg_zero := math.f64_from_bits(u64(0x8000000000000000))
	c_pos0 := shrink_f64_toward(0.0, neg_zero, 0) or {
		assert false
		return
	}
	assert math.f64_bits(c_pos0) == u64(0x8000000000000000)
	assert shrink_f64_toward(0.0, neg_zero, 1) == none
	assert shrink_f64_toward(neg_zero, neg_zero, 0) == none

	// f64 finite subnormal strict ULP progress
	sub := math.f64_from_bits(u64(16))
	c_sub := shrink_f64_toward(sub, 0.0, 1) or {
		assert false
		return
	}
	assert c_sub > 0.0 && c_sub < sub
}

fn gen_i64_range(mut rng random.Rng, size int, _ voidptr) !i64 {
	return sample_i64(mut rng, 0, i64(size) + 100, uniform_bias())
}

fn prop_lt_50_code_700(v i64, _ voidptr) Verdict {
	if v >= 50 {
		return verdict_fail(700)
	}
	return verdict_pass()
}

fn shrink_i64_toward_zero(cur i64, attempt int, _ voidptr) ?i64 {
	return shrink_i64_toward(cur, 0, attempt)
}

fn test_property_falsify_shrink_and_replay_law() {
	s := seed_from_u64(2026, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	gen := new_gen[i64](gen_i64_range, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr := new_shrinker[i64](shrink_i64_toward_zero, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rep := run_property[i64](PropertyConfig{
		seed:                s
		cases:               50
		max_discards:        10
		min_size:            0
		max_size:            200
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    64
		max_shrink_attempts: 128
		value_lifetime:      .value_pod
	}, gen, prop_lt_50_code_700, shr, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep.destroy()
	}
	assert rep.status == .falsified
	assert !rep.passed
	assert rep.failure_code == 700
	assert rep.counterexample == 50
	// Replay original failing input
	orig := gen.sample(rep.failing_seed, rep.failing_case_size) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert prop_lt_50_code_700(orig, unsafe { nil }).status == .fail
	assert prop_lt_50_code_700(rep.counterexample, unsafe { nil }).failure_code == 700
}

// Stateful model test: buggy bounded counter (overflows past threshold K = 3)
struct CounterModel {
mut:
	val int
}

struct CounterSut {
mut:
	val int
}

enum CounterCmd {
	inc
	noop
}

struct CounterTracker {
mut:
	inits    int
	destroys int
}

fn counter_init(_ Seed, ud voidptr) !(CounterModel, CounterSut) {
	mut tr := unsafe { &CounterTracker(ud) }
	tr.inits++
	return CounterModel{
		val: 0
	}, CounterSut{
		val: 0
	}
}

fn counter_gen(mut rng random.Rng, _ &CounterModel, _ int, _ voidptr) !CounterCmd {
	if rng.next_bool()! {
		return CounterCmd.inc
	}
	return CounterCmd.noop
}

fn counter_step_buggy(mut m CounterModel, mut s CounterSut, cmd CounterCmd, _ voidptr) StepResult {
	if cmd == .noop {
		return StepResult{
			outcome:      .rejected
			failure_code: 0
		}
	}
	m.val++
	s.val++
	if s.val >= 3 {
		// Planted bug: SUT wraps/corrupts at >= 3
		return StepResult{
			outcome:      .mismatch
			failure_code: 901
		}
	}
	return StepResult{
		outcome:      .accepted
		failure_code: 0
	}
}

fn counter_step_noop_only(mut _ CounterModel, mut _ CounterSut, _ CounterCmd, _ voidptr) StepResult {
	return StepResult{
		outcome:      .rejected
		failure_code: 0
	}
}

fn counter_step_unset(mut _ CounterModel, mut _ CounterSut, _ CounterCmd, _ voidptr) StepResult {
	return StepResult{
		outcome:      .unset
		failure_code: 0
	}
}

fn counter_destroy(mut _ CounterModel, mut _ CounterSut, ud voidptr) {
	mut tr := unsafe { &CounterTracker(ud) }
	tr.destroys++
}

fn test_model_shrink_and_vacuous_laws() {
	s := seed_from_u64(77, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut tr1 := CounterTracker{}
	mut rep := run_model[CounterModel, CounterSut, CounterCmd](ModelConfig{
		seed:                s
		restarts:            5
		steps_per_run:       12
		min_accepted_steps:  5
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    32
		max_shrink_attempts: 64
	}, counter_init, counter_gen, counter_step_buggy, counter_destroy, &tr1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.status == .falsified
	assert !rep.passed
	assert rep.failure_code == 901
	assert rep.shrunk_cmd_len == 3
	assert rep.mismatch_step == 2
	assert !rep.shrink_budget_exhausted
	assert tr1.inits == tr1.destroys
	rep.destroy()
	rep.destroy()

	// Budget-limited model shrink sets shrink_budget_exhausted == true
	mut tr1b := CounterTracker{}
	mut rep_lim := run_model[CounterModel, CounterSut, CounterCmd](ModelConfig{
		seed:                s
		restarts:            5
		steps_per_run:       12
		min_accepted_steps:  5
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    1
		max_shrink_attempts: 1
	}, counter_init, counter_gen, counter_step_buggy, counter_destroy, &tr1b) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_lim.status == .falsified
	assert rep_lim.shrink_budget_exhausted
	assert tr1b.inits == tr1b.destroys
	rep_lim.destroy()

	// Vacuous transitions detection
	mut tr2 := CounterTracker{}
	mut vac := run_model[CounterModel, CounterSut, CounterCmd](ModelConfig{
		seed:               s
		restarts:           2
		steps_per_run:      5
		min_accepted_steps: 1
		shrink_policy:      .disabled
	}, counter_init, counter_gen, counter_step_noop_only, counter_destroy, &tr2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert vac.status == .vacuous_transitions
	assert !vac.passed
	assert tr2.inits == tr2.destroys
	vac.destroy()

	// Unset outcome fails closed with err_invalid_verdict and still calls destroy_fn
	mut tr3 := CounterTracker{}
	if _ := run_model[CounterModel, CounterSut, CounterCmd](ModelConfig{
		seed:               s
		restarts:           1
		steps_per_run:      3
		min_accepted_steps: 1
		shrink_policy:      .disabled
	}, counter_init, counter_gen, counter_step_unset, counter_destroy, &tr3) {
		assert false
	} else {
		code := errors.code_of(err)
		errors.destroy_error(err)
		assert code == err_invalid_verdict
	}
	assert tr3.inits == tr3.destroys
}
