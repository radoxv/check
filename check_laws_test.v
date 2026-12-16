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

// --- Exhaustive combinators: independent recursive oracles & differential laws ---

fn oracle_rec_seqs(alphabet []u8, target_len int, mut prefix []u8, depth int, mut out [][]u8) {
	if depth == target_len {
		mut copy := []u8{}
		if target_len > 0 {
			copy = []u8{len: target_len}
			for i in 0 .. target_len {
				copy[i] = prefix[i]
			}
		}
		out << copy
		return
	}
	for sym in alphabet {
		prefix[depth] = sym
		oracle_rec_seqs(alphabet, target_len, mut prefix, depth + 1, mut out)
	}
}

fn oracle_all_seqs(alphabet []u8, min_len int, max_len int, cap_hint int) [][]u8 {
	mut out := [][]u8{cap: cap_hint}
	mut prefix := if max_len > 0 { []u8{len: max_len} } else { []u8{} }
	defer {
		if prefix.cap > 0 {
			unsafe { prefix.free() }
		}
	}
	for l := min_len; l <= max_len; l++ {
		oracle_rec_seqs(alphabet, l, mut prefix, 0, mut out)
	}
	return out
}

fn free_nested_u8(mut list [][]u8) {
	for i in 0 .. list.len {
		if list[i].cap > 0 {
			unsafe { list[i].free() }
		}
	}
	if list.cap > 0 {
		unsafe { list.free() }
	}
	list = [][]u8{}
}

struct SeqCompareCtx {
	expected [][]u8
mut:
	idx     int
	matched bool
}

fn law_seq_compare_cb(seq []u8, ud voidptr) Verdict {
	mut ctx := unsafe { &SeqCompareCtx(ud) }
	if ctx.idx >= ctx.expected.len || seq.len != ctx.expected[ctx.idx].len {
		ctx.matched = false
		return verdict_fail(1)
	}
	for i in 0 .. seq.len {
		if seq[i] != ctx.expected[ctx.idx][i] {
			ctx.matched = false
			return verdict_fail(2)
		}
	}
	ctx.idx++
	return verdict_pass()
}

struct MultiFaultSeqCtx {
	target_a []u8
	target_b []u8
}

fn slice_eq_u8(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	for i in 0 .. a.len {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

fn law_seq_multi_fault_cb(seq []u8, ud voidptr) Verdict {
	ctx := unsafe { &MultiFaultSeqCtx(ud) }
	if slice_eq_u8(seq, ctx.target_a) {
		return verdict_fail(811)
	}
	if slice_eq_u8(seq, ctx.target_b) {
		return verdict_fail(812)
	}
	return verdict_pass()
}

fn test_exhaustive_seq_recursive_oracle_and_decode_bijection_law() {
	// Test |A| = 1, 2, 3, 4 with both min_len == 0 and min_len > 0.
	alpha1 := [u8(`x`)]
	alpha2 := [u8(`a`), u8(`b`)]
	alpha3 := [u8(`a`), u8(`b`), u8(`c`)]
	alpha4 := [u8(`0`), u8(`1`), u8(`2`), u8(`3`)]
	defer {
		unsafe {
			alpha1.free()
			alpha2.free()
			alpha3.free()
			alpha4.free()
		}
	}

	min_lens := [0, 0, 1, 0]!
	max_lens := [4, 5, 4, 3]!
	closed_totals := [u64(5), u64(63), u64(120), u64(85)]!

	for case_i in 0 .. 4 {
		alpha := match case_i {
			0 { alpha1 }
			1 { alpha2 }
			2 { alpha3 }
			else { alpha4 }
		}
		min_l := min_lens[case_i]
		max_l := max_lens[case_i]
		expected_total := closed_totals[case_i]
		assert (count_exhaustive_seqs(alpha.len, min_l, max_l) or { panic('count') }) == expected_total

		mut expected := oracle_all_seqs(alpha, min_l, max_l, int(expected_total))
		assert u64(expected.len) == expected_total

		cfg := ExhaustiveSeqConfig{
			min_len:       min_l
			max_len:       max_l
			max_cases:     expected_total
			budget_policy: .require_complete
		}
		mut cmp_ctx := SeqCompareCtx{
			expected: expected
			idx:      0
			matched:  true
		}
		mut rep := run_exhaustive_seq[u8](cfg, alpha, law_seq_compare_cb, &cmp_ctx) or {
			free_nested_u8(mut expected)
			errors.destroy_error(err)
			assert false
			return
		}
		assert rep.status == .passed && rep.passed && rep.cases_run == expected_total
		assert cmp_ctx.matched && cmp_ctx.idx == expected.len
		rep.destroy()

		// Bijection check: decode_exhaustive_seq_into matches every single index 0..total-1.
		mut dec_buf := if max_l > 0 { []u8{len: max_l} } else { []u8{} }
		for idx := u64(0); idx < expected_total; idx++ {
			dec_len := decode_exhaustive_seq_into[u8](cfg, alpha, idx, mut dec_buf) or {
				if dec_buf.cap > 0 {
					unsafe { dec_buf.free() }
				}
				free_nested_u8(mut expected)
				errors.destroy_error(err)
				assert false
				return
			}
			exp_seq := expected[int(idx)]
			assert dec_len == exp_seq.len
			for k in 0 .. dec_len {
				assert dec_buf[k] == exp_seq[k]
			}
		}
		if dec_buf.cap > 0 {
			unsafe { dec_buf.free() }
		}

		// Exact-mutant injection: when two targets fail, shortest/lex-earliest MUST be returned.
		probe_indices := [0, 1, expected.len / 2, expected.len - 1]!
		for p_idx in probe_indices {
			later_idx := if expected.len - p_idx > 2 { p_idx + 2 } else { expected.len - 1 }
			mf_ctx := MultiFaultSeqCtx{
				target_a: expected[p_idx]
				target_b: expected[later_idx]
			}
			mut frep := run_exhaustive_seq[u8](cfg, alpha, law_seq_multi_fault_cb, voidptr(&mf_ctx)) or {
				free_nested_u8(mut expected)
				errors.destroy_error(err)
				assert false
				return
			}
			assert frep.status == .falsified && !frep.passed && frep.has_counterexample
			assert frep.failing_case_index == u64(p_idx)
			assert frep.cases_run == u64(p_idx) + 1
			assert frep.failure_code == 811
			assert slice_eq_u8(frep.counterexample, expected[p_idx])
			frep.destroy()
		}
		free_nested_u8(mut expected)
	}
}

struct PairRecord {
mut:
	a []u8
	b []u8
}

fn free_pair_records(mut list []PairRecord) {
	for i in 0 .. list.len {
		if list[i].a.cap > 0 {
			unsafe { list[i].a.free() }
		}
		if list[i].b.cap > 0 {
			unsafe { list[i].b.free() }
		}
	}
	if list.cap > 0 {
		unsafe { list.free() }
	}
	list = []PairRecord{}
}

fn clone_u8_slice(src []u8) []u8 {
	if src.len == 0 {
		return []u8{}
	}
	mut dst := []u8{len: src.len}
	for i in 0 .. src.len {
		dst[i] = src[i]
	}
	return dst
}

struct PairCollectCtx {
mut:
	records []PairRecord
}

fn law_pair_collect_cb(a []u8, b []u8, ud voidptr) Verdict {
	mut ctx := unsafe { &PairCollectCtx(ud) }
	ctx.records << PairRecord{
		a: clone_u8_slice(a)
		b: clone_u8_slice(b)
	}
	return verdict_pass()
}

// Independent full 2-row Wagner-Fischer DP oracle for unit-cost Levenshtein distance.
fn oracle_levenshtein_dp(a []u8, b []u8) int {
	if a.len == 0 {
		return b.len
	}
	if b.len == 0 {
		return a.len
	}
	mut prev := []int{len: b.len + 1}
	mut curr := []int{len: b.len + 1}
	defer {
		unsafe {
			prev.free()
			curr.free()
		}
	}
	for j := 0; j <= b.len; j++ {
		prev[j] = j
	}
	for i := 1; i <= a.len; i++ {
		curr[0] = i
		for j := 1; j <= b.len; j++ {
			sub := prev[j - 1] + if a[i - 1] == b[j - 1] { 0 } else { 1 }
			del := prev[j] + 1
			ins := curr[j - 1] + 1
			mut best := sub
			if del < best {
				best = del
			}
			if ins < best {
				best = ins
			}
			curr[j] = best
		}
		for j := 0; j <= b.len; j++ {
			prev[j] = curr[j]
		}
	}
	return prev[b.len]
}

// Deliberately buggy affix-trimmer: trims suffix against full len without respecting prefix overlap.
fn buggy_overlap_affix_levenshtein(a []u8, b []u8) int {
	min_l := if a.len < b.len { a.len } else { b.len }
	mut p := 0
	for p < min_l && a[p] == b[p] {
		p++
	}
	mut s := 0
	for s < min_l && a[a.len - 1 - s] == b[b.len - 1 - s] {
		s++
	}
	// Bug: when p + s > min_l (e.g. "a" vs "aba": p=1, s=1, min_l=1), clamps wrongly to 0!
	if p + s > min_l {
		return 0
	}
	return oracle_levenshtein_dp(a[p..a.len - s], b[p..b.len - s])
}

fn law_diff_buggy_levenshtein_cb(a []u8, b []u8, _ voidptr) Verdict {
	expected := oracle_levenshtein_dp(a, b)
	actual := buggy_overlap_affix_levenshtein(a, b)
	if actual != expected {
		return verdict_fail(820)
	}
	return verdict_pass()
}

fn oracle_pairs_by_total_len(alpha []u8, min_a int, max_a int, min_b int, max_b int, cap_hint int) []PairRecord {
	mut out := []PairRecord{cap: cap_hint}
	for total_l := min_a + min_b; total_l <= max_a + max_b; total_l++ {
		for la := min_a; la <= max_a; la++ {
			lb := total_l - la
			if lb < min_b || lb > max_b {
				continue
			}
			mut sa_list := oracle_all_seqs(alpha, la, la, 64)
			mut sb_list := oracle_all_seqs(alpha, lb, lb, 64)
			for sa in sa_list {
				for sb in sb_list {
					out << PairRecord{
						a: clone_u8_slice(sa)
						b: clone_u8_slice(sb)
					}
				}
			}
			free_nested_u8(mut sa_list)
			free_nested_u8(mut sb_list)
		}
	}
	return out
}

fn test_exhaustive_pairs_oracle_and_both_orders_law() {
	alpha := [u8(`a`), u8(`b`)]
	alpha1 := [u8(`z`)]
	alpha3 := [u8(`a`), u8(`b`), u8(`c`)]
	defer {
		unsafe {
			alpha.free()
			alpha1.free()
			alpha3.free()
		}
	}
	// Asymmetric bounds: len_a in 0..2 (7 seqs), len_b in 1..3 (14 seqs) -> 98 pairs.
	cfg_total := ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     1
		max_len_b:     3
		max_cases:     98
		budget_policy: .require_complete
		order:         .by_total_len
	}
	cfg_prod := ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     1
		max_len_b:     3
		max_cases:     98
		budget_policy: .require_complete
		order:         .by_first_then_second
	}
	assert (count_exhaustive_pairs(2, 0, 2, 1, 3) or { panic('pair count') }) == u64(98)

	// 1. Verify .by_total_len element-for-element against independent recursive Cartesian oracle
	// across |A|=2 asymmetric (98 pairs), |A|=1 (12 pairs), and |A|=3 (169 pairs), plus decode bijection.
	mut exp_t := oracle_pairs_by_total_len(alpha, 0, 2, 1, 3, 98)
	assert exp_t.len == 98
	mut col_t := PairCollectCtx{
		records: []PairRecord{cap: 98}
	}
	mut rep_t := run_exhaustive_pairs[u8](cfg_total, alpha, law_pair_collect_cb, &col_t) or {
		free_pair_records(mut exp_t)
		free_pair_records(mut col_t.records)
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_t.destroy()
	}
	assert rep_t.status == .passed && rep_t.cases_run == 98 && col_t.records.len == 98
	mut dec_a := []u8{len: 3}
	mut dec_b := []u8{len: 3}
	defer {
		unsafe {
			dec_a.free()
			dec_b.free()
		}
	}
	for i := 0; i < exp_t.len; i++ {
		assert slice_eq_u8(col_t.records[i].a, exp_t[i].a)
		assert slice_eq_u8(col_t.records[i].b, exp_t[i].b)
		lens := decode_exhaustive_pair_into[u8](cfg_total, alpha, u64(i), mut dec_a, mut dec_b) or {
			free_pair_records(mut exp_t)
			free_pair_records(mut col_t.records)
			errors.destroy_error(err)
			assert false
			return
		}
		assert lens.len_a == exp_t[i].a.len && lens.len_b == exp_t[i].b.len
		assert slice_eq_u8(dec_a[..lens.len_a], exp_t[i].a)
		assert slice_eq_u8(dec_b[..lens.len_b], exp_t[i].b)
	}
	free_pair_records(mut exp_t)
	free_pair_records(mut col_t.records)

	// |A|=1 (0..2 x 0..3 -> 12 pairs) and |A|=3 (0..2 x 0..2 -> 169 pairs) under .by_total_len.
	cfg_a1 := ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     3
		max_cases:     12
		budget_policy: .require_complete
		order:         .by_total_len
	}
	mut exp_a1 := oracle_pairs_by_total_len(alpha1, 0, 2, 0, 3, 12)
	mut col_a1 := PairCollectCtx{
		records: []PairRecord{cap: 12}
	}
	mut rep_a1 := run_exhaustive_pairs[u8](cfg_a1, alpha1, law_pair_collect_cb, &col_a1) or {
		free_pair_records(mut exp_a1)
		free_pair_records(mut col_a1.records)
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_a1.destroy()
	}
	assert rep_a1.passed && col_a1.records.len == exp_a1.len && exp_a1.len == 12
	for i := 0; i < exp_a1.len; i++ {
		assert slice_eq_u8(col_a1.records[i].a, exp_a1[i].a)
		assert slice_eq_u8(col_a1.records[i].b, exp_a1[i].b)
		lens := decode_exhaustive_pair_into[u8](cfg_a1, alpha1, u64(i), mut dec_a, mut dec_b) or {
			free_pair_records(mut exp_a1)
			free_pair_records(mut col_a1.records)
			errors.destroy_error(err)
			assert false
			return
		}
		assert slice_eq_u8(dec_a[..lens.len_a], exp_a1[i].a)
		assert slice_eq_u8(dec_b[..lens.len_b], exp_a1[i].b)
	}
	free_pair_records(mut exp_a1)
	free_pair_records(mut col_a1.records)

	cfg_a3 := ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     2
		max_cases:     169
		budget_policy: .require_complete
		order:         .by_total_len
	}
	mut exp_a3 := oracle_pairs_by_total_len(alpha3, 0, 2, 0, 2, 169)
	mut col_a3 := PairCollectCtx{
		records: []PairRecord{cap: 169}
	}
	mut rep_a3 := run_exhaustive_pairs[u8](cfg_a3, alpha3, law_pair_collect_cb, &col_a3) or {
		free_pair_records(mut exp_a3)
		free_pair_records(mut col_a3.records)
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_a3.destroy()
	}
	assert rep_a3.passed && col_a3.records.len == exp_a3.len && exp_a3.len == 169
	for i := 0; i < exp_a3.len; i++ {
		assert slice_eq_u8(col_a3.records[i].a, exp_a3[i].a)
		assert slice_eq_u8(col_a3.records[i].b, exp_a3[i].b)
		lens := decode_exhaustive_pair_into[u8](cfg_a3, alpha3, u64(i), mut dec_a, mut dec_b) or {
			free_pair_records(mut exp_a3)
			free_pair_records(mut col_a3.records)
			errors.destroy_error(err)
			assert false
			return
		}
		assert slice_eq_u8(dec_a[..lens.len_a], exp_a3[i].a)
		assert slice_eq_u8(dec_b[..lens.len_b], exp_a3[i].b)
	}
	free_pair_records(mut exp_a3)
	free_pair_records(mut col_a3.records)

	// 2. Verify .by_first_then_second against Cartesian product of independent recursive sequences.
	mut seqs_a := oracle_all_seqs(alpha, 0, 2, 7)
	mut seqs_b := oracle_all_seqs(alpha, 1, 3, 14)
	mut col_p := PairCollectCtx{
		records: []PairRecord{cap: 98}
	}
	mut rep_p := run_exhaustive_pairs[u8](cfg_prod, alpha, law_pair_collect_cb, &col_p) or {
		free_nested_u8(mut seqs_a)
		free_nested_u8(mut seqs_b)
		free_pair_records(mut col_p.records)
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_p.destroy()
	}
	assert rep_p.status == .passed && col_p.records.len == 98
	mut k := 0
	for sa in seqs_a {
		for sb in seqs_b {
			assert slice_eq_u8(col_p.records[k].a, sa)
			assert slice_eq_u8(col_p.records[k].b, sb)
			lens := decode_exhaustive_pair_into[u8](cfg_prod, alpha, u64(k), mut dec_a, mut dec_b) or {
				free_nested_u8(mut seqs_a)
				free_nested_u8(mut seqs_b)
				free_pair_records(mut col_p.records)
				errors.destroy_error(err)
				assert false
				return
			}
			assert slice_eq_u8(dec_a[..lens.len_a], sa)
			assert slice_eq_u8(dec_b[..lens.len_b], sb)
			k++
		}
	}
	free_nested_u8(mut seqs_a)
	free_nested_u8(mut seqs_b)
	free_pair_records(mut col_p.records)

	// 3. Differential oracle against buggy overlapping affix-trimmer finds minimal ("a", "aa") (total len 3!).
	// "a" vs "aa": p=1, s=1, min_l=1 -> p+s=2 > 1 -> buggy returns 0 instead of 1!
	mut diff_rep := run_exhaustive_pairs[u8](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     4
		min_len_b:     0
		max_len_b:     4
		max_cases:     2000
		budget_policy: .require_complete
		order:         .by_total_len
	}, alpha, law_diff_buggy_levenshtein_cb, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		diff_rep.destroy()
	}
	assert diff_rep.status == .falsified && diff_rep.failure_code == 820
	assert diff_rep.counterexample_a.len == 1 && diff_rep.counterexample_b.len == 2
	assert diff_rep.counterexample_a[0] == u8(`a`)
	assert diff_rep.counterexample_b[0] == u8(`a`) && diff_rep.counterexample_b[1] == u8(`a`)
	// Verify direct replay of failing_case_index reproduces the exact minimal counterexample.
	mut replay_a := []u8{len: 4}
	mut replay_b := []u8{len: 4}
	defer {
		unsafe {
			replay_a.free()
			replay_b.free()
		}
	}
	rlens := decode_exhaustive_pair_into[u8](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     4
		min_len_b:     0
		max_len_b:     4
		max_cases:     2000
		budget_policy: .require_complete
		order:         .by_total_len
	}, alpha, diff_rep.failing_case_index, mut replay_a, mut replay_b) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert slice_eq_u8(replay_a[..rlens.len_a], diff_rep.counterexample_a)
	assert slice_eq_u8(replay_b[..rlens.len_b], diff_rep.counterexample_b)
}

fn oracle_rec_cuts(input_len int, target_k int, allow_empty bool, start_pos int, depth int, mut cur []int, mut out [][]int) {
	if depth == target_k {
		mut copy := []int{}
		if target_k > 0 {
			copy = []int{len: target_k}
			for i in 0 .. target_k {
				copy[i] = cur[i]
			}
		}
		out << copy
		return
	}
	if allow_empty {
		for pos := start_pos; pos <= input_len; pos++ {
			cur[depth] = pos
			oracle_rec_cuts(input_len, target_k, true, pos, depth + 1, mut cur, mut out)
		}
	} else {
		rem := target_k - 1 - depth
		max_pos := input_len - 1 - rem
		for pos := start_pos; pos <= max_pos; pos++ {
			cur[depth] = pos
			oracle_rec_cuts(input_len, target_k, false, pos + 1, depth + 1, mut cur, mut out)
		}
	}
}

fn free_nested_int(mut list [][]int) {
	for i in 0 .. list.len {
		if list[i].cap > 0 {
			unsafe { list[i].free() }
		}
	}
	if list.cap > 0 {
		unsafe { list.free() }
	}
	list = [][]int{}
}

struct CutsCompareCtx {
	expected [][]int
mut:
	idx     int
	matched bool
}

fn law_cuts_compare_cb(_ []u8, cuts []int, ud voidptr) Verdict {
	mut ctx := unsafe { &CutsCompareCtx(ud) }
	if ctx.idx >= ctx.expected.len || cuts.len != ctx.expected[ctx.idx].len {
		ctx.matched = false
		return verdict_fail(1)
	}
	for i in 0 .. cuts.len {
		if cuts[i] != ctx.expected[ctx.idx][i] {
			ctx.matched = false
			return verdict_fail(2)
		}
	}
	ctx.idx++
	return verdict_pass()
}

// Streaming escape-pair counter: counts escaped 'x' after '\' in one shot vs chunked with a planted bug.
fn oracle_count_escaped_x(input []u8) int {
	mut count := 0
	mut escaped := false
	for b in input {
		if escaped {
			if b == u8(`x`) {
				count++
			}
			escaped = false
		} else if b == u8(`\\`) {
			escaped = true
		}
	}
	return count
}

// Planted streaming bug: forgets escape carry across chunk boundaries!
fn buggy_chunked_count_escaped_x(input []u8, cuts []int) int {
	mut total := 0
	mut start := 0
	for c in cuts {
		total += oracle_count_escaped_x(input[start..c])
		start = c
	}
	total += oracle_count_escaped_x(input[start..])
	return total
}

fn law_diff_chunk_escape_cb(input []u8, cuts []int, ud voidptr) Verdict {
	expected := unsafe { *(&int(ud)) }
	actual := buggy_chunked_count_escaped_x(input, cuts)
	if actual != expected {
		return verdict_fail(830)
	}
	return verdict_pass()
}

// Synthetic 64-bit bit-mask matcher with a planted bug at length == 64 (bit 63 shift/mask error).
fn oracle_has_all_a(seq []u8) bool {
	for b in seq {
		if b != u8(`a`) {
			return false
		}
	}
	return true
}

fn buggy_bit63_all_a(seq []u8) bool {
	if seq.len == 64 {
		// Planted boundary defect invisible to any exhaustive suite restricted to len <= 8.
		return false
	}
	return oracle_has_all_a(seq)
}

fn law_bit63_diff_cb(seq []u8, _ voidptr) Verdict {
	if buggy_bit63_all_a(seq) != oracle_has_all_a(seq) {
		return verdict_fail(840)
	}
	return verdict_pass()
}

fn test_exhaustive_chunk_splits_oracle_and_word_boundary_suite_law() {
	// 1. Recursive combination/composition oracle across both policies and input_len 0..5.
	policies := [ChunkSplitPolicy.non_empty_chunks, .allow_empty_chunks]!
	for pol in policies {
		for n := 0; n <= 5; n++ {
			mut data := if n > 0 { []u8{len: n, init: u8(`a`)} } else { []u8{} }
			max_c := 3
			total := count_exhaustive_chunk_splits(n, 0, max_c, pol) or {
				if data.cap > 0 {
					unsafe { data.free() }
				}
				errors.destroy_error(err)
				assert false
				return
			}
			mut expected := [][]int{cap: int(total)}
			mut cur := []int{len: max_c}
			for k := 0; k <= max_c; k++ {
				if k == 0 {
					expected << []int{}
				} else if pol == .allow_empty_chunks {
					oracle_rec_cuts(n, k, true, 0, 0, mut cur, mut expected)
				} else if n >= 2 && k <= n - 1 {
					oracle_rec_cuts(n, k, false, 1, 0, mut cur, mut expected)
				}
			}
			unsafe { cur.free() }
			assert u64(expected.len) == total

			cfg := ExhaustiveChunkSplitConfig{
				min_cuts:      0
				max_cuts:      max_c
				max_cases:     total
				budget_policy: .require_complete
				split_policy:  pol
			}
			mut cmp := CutsCompareCtx{
				expected: expected
				idx:      0
				matched:  true
			}
			mut rep := run_exhaustive_chunk_splits[u8](cfg, data, law_cuts_compare_cb, &cmp) or {
				if data.cap > 0 {
					unsafe { data.free() }
				}
				free_nested_int(mut expected)
				errors.destroy_error(err)
				assert false
				return
			}
			assert rep.status == .passed && rep.cases_run == total && cmp.matched
				&& cmp.idx == expected.len
			rep.destroy()

			// Decode bijection for every case_index.
			mut dec_cuts := []int{len: max_c}
			for idx := u64(0); idx < total; idx++ {
				dk := decode_exhaustive_chunk_split_into(cfg, n, idx, mut dec_cuts) or {
					unsafe { dec_cuts.free() }
					if data.cap > 0 {
						unsafe { data.free() }
					}
					free_nested_int(mut expected)
					errors.destroy_error(err)
					assert false
					return
				}
				exp_c := expected[int(idx)]
				assert dk == exp_c.len
				for j in 0 .. dk {
					assert dec_cuts[j] == exp_c[j]
				}
			}
			unsafe { dec_cuts.free() }
			if data.cap > 0 {
				unsafe { data.free() }
			}
			free_nested_int(mut expected)
		}
	}

	// 2. Streaming chunk-cut differential test across 129-byte word-boundary payload (escape at 63/64 and 127/128).
	mut payload := []u8{len: 129, init: u8(`a`)}
	defer {
		unsafe { payload.free() }
	}
	payload[63] = u8(`\\`)
	payload[64] = u8(`x`)
	payload[127] = u8(`\\`)
	payload[128] = u8(`x`)
	expected_esc := oracle_count_escaped_x(payload)
	assert expected_esc == 2

	chunk_cfg := ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      1
		max_cases:     256
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}
	mut crep := run_exhaustive_chunk_splits[u8](chunk_cfg, payload, law_diff_chunk_escape_cb,
		voidptr(&expected_esc)) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		crep.destroy()
	}
	assert crep.status == .falsified && crep.failure_code == 830
	assert crep.failing_cuts.len == 1 && crep.failing_cuts[0] == 64
	assert crep.failing_case_index == 64 // 0: [], 1..63: [1]..[63], 64: [64]

	// 3. Word-boundary epistemic law: short exhaustive len<=6 passes, targeted 63/64/65 & 127/128/129 catches bit-63 defect.
	alpha2 := [u8(`a`), u8(`b`)]
	alpha1 := [u8(`a`)]
	defer {
		unsafe {
			alpha2.free()
			alpha1.free()
		}
	}
	mut short_rep := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       6
		max_cases:     256
		budget_policy: .require_complete
	}, alpha2, law_bit63_diff_cb, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		short_rep.destroy()
	}
	assert short_rep.status == .passed && short_rep.cases_run == 127

	mut wb_rep := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       63
		max_len:       65
		max_cases:     8
		budget_policy: .require_complete
	}, alpha1, law_bit63_diff_cb, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		wb_rep.destroy()
	}
	assert wb_rep.status == .falsified && wb_rep.failure_code == 840
	assert wb_rep.counterexample.len == 64 && wb_rep.failing_case_index == 1

	mut wb128_rep := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       127
		max_len:       129
		max_cases:     8
		budget_policy: .require_complete
	}, alpha1, law_bit63_diff_cb, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		wb128_rep.destroy()
	}
	assert wb128_rep.status == .passed && wb128_rep.cases_run == 3
}

// --- AC-72 Differential 1-Minimality & Non-Monotonic Laws ---

struct LawScatteredBytesSpec {
	tokens []u8
	code   int
}

fn law_ddmin_scattered_bytes(cand []u8, ud voidptr) Verdict {
	sp := unsafe { &LawScatteredBytesSpec(ud) }
	mut ti := 0
	for b in cand {
		if b == sp.tokens[ti] {
			ti++
			if ti == sp.tokens.len {
				return verdict_fail(sp.code)
			}
		}
	}
	return verdict_pass()
}

struct LawScatteredIdxSpec {
	targets []int
	code    int
}

fn law_ddmin_scattered_indices(indices []int, ud voidptr) Verdict {
	sp := unsafe { &LawScatteredIdxSpec(ud) }
	mut ti := 0
	for idx in indices {
		if idx == sp.targets[ti] {
			ti++
			if ti == sp.targets.len {
				return verdict_fail(sp.code)
			}
		}
	}
	return verdict_pass()
}

// Non-monotonic predicate: fails iff 'A' is present AND count of 'C' is even.
fn law_ddmin_non_monotonic(cand []u8, _ voidptr) Verdict {
	mut has_a := false
	mut c_count := 0
	for b in cand {
		if b == u8(`A`) {
			has_a = true
		} else if b == u8(`C`) {
			c_count++
		}
	}
	if has_a && (c_count % 2 == 0) {
		return verdict_fail(717)
	}
	return verdict_pass()
}

fn oracle_verify_one_minimal_bytes(witness []u8, pred DdminBytesFn, ud voidptr, expected_code int) bool {
	v0 := pred(witness, ud)
	if v0.status != .fail || v0.failure_code != expected_code {
		return false
	}
	if witness.len == 0 {
		return true
	}
	mut sub := []u8{len: witness.len - 1}
	defer {
		unsafe { sub.free() }
	}
	for skip := 0; skip < witness.len; skip++ {
		mut p := 0
		for i := 0; i < witness.len; i++ {
			if i != skip {
				sub[p] = witness[i]
				p++
			}
		}
		vs := pred(sub, ud)
		if vs.status == .fail && vs.failure_code == expected_code {
			return false
		}
	}
	return true
}

fn oracle_verify_one_minimal_indices(witness []int, pred DdminIndicesFn, ud voidptr, expected_code int) bool {
	v0 := pred(witness, ud)
	if v0.status != .fail || v0.failure_code != expected_code {
		return false
	}
	if witness.len == 0 {
		return true
	}
	mut sub := []int{len: witness.len - 1}
	defer {
		unsafe { sub.free() }
	}
	for skip := 0; skip < witness.len; skip++ {
		mut p := 0
		for i := 0; i < witness.len; i++ {
			if i != skip {
				sub[p] = witness[i]
				p++
			}
		}
		vs := pred(sub, ud)
		if vs.status == .fail && vs.failure_code == expected_code {
			return false
		}
	}
	return true
}

fn test_law_ddmin_exact_one_minimality_and_non_monotonic() {
	sizes := [64, 256, 1024]!
	mut toks2 := []u8{len: 2}
	toks2[0] = u8(`X`)
	toks2[1] = u8(`Y`)
	mut toks4 := []u8{len: 4}
	toks4[0] = u8(`W`)
	toks4[1] = u8(`X`)
	toks4[2] = u8(`Y`)
	toks4[3] = u8(`Z`)
	defer {
		unsafe {
			toks2.free()
			toks4.free()
		}
	}

	for n in sizes {
		for k_mode in 0 .. 2 {
			toks := if k_mode == 0 { toks2 } else { toks4 }
			mut inp := []u8{len: n, init: u8(`.`)}
			mut targets := []int{len: toks.len}
			for i := 0; i < toks.len; i++ {
				pos := ((i + 1) * n) / (toks.len + 1)
				inp[pos] = toks[i]
				targets[i] = pos
			}
			sp_b := LawScatteredBytesSpec{
				tokens: toks
				code:   700 + k_mode
			}
			sp_i := LawScatteredIdxSpec{
				targets: targets
				code:    800 + k_mode
			}
			cfg_nocache := DdminConfig{
				max_evals:    2048
				max_steps:    2048
				match_policy: .same_failure_code
				dedup_policy: .disabled
			}
			cfg_cache := DdminConfig{
				max_evals:         2048
				max_steps:         2048
				match_policy:      .same_failure_code
				dedup_policy:      .exact_bounded
				max_cache_entries: 512
				max_cache_bytes:   262144
			}
			// Bytes: both .disabled and .exact_bounded must achieve exact 1-minimality.
			mut rb1 := ddmin_bytes(inp, cfg_nocache, law_ddmin_scattered_bytes, &sp_b) or {
				unsafe {
					inp.free()
					targets.free()
				}
				errors.destroy_error(err)
				assert false
				return
			}
			mut rb2 := ddmin_bytes(inp, cfg_cache, law_ddmin_scattered_bytes, &sp_b) or {
				rb1.destroy()
				unsafe {
					inp.free()
					targets.free()
				}
				errors.destroy_error(err)
				assert false
				return
			}
			mut rb3 := ddmin_bytes(inp, cfg_cache, law_ddmin_scattered_bytes, &sp_b) or {
				rb1.destroy()
				rb2.destroy()
				unsafe {
					inp.free()
					targets.free()
				}
				errors.destroy_error(err)
				assert false
				return
			}
			assert rb1.status == .minimized_one_minimal && rb1.is_one_minimal
			assert rb2.status == .minimized_one_minimal && rb2.is_one_minimal
			assert rb1.minimized_len == toks.len && rb2.minimized_len == toks.len
			assert rb2.evals_run <= rb1.evals_run
			// Determinism: repeat run produces exact same stats & witness.
			assert rb2.evals_run == rb3.evals_run && rb2.cache_hits == rb3.cache_hits
			assert slice_eq_u8(rb1.witness, toks)
			assert slice_eq_u8(rb2.witness, toks)
			assert slice_eq_u8(rb3.witness, toks)
			assert oracle_verify_one_minimal_bytes(rb1.witness, law_ddmin_scattered_bytes, &sp_b,
				sp_b.code)
			assert oracle_verify_one_minimal_bytes(rb2.witness, law_ddmin_scattered_bytes, &sp_b,
				sp_b.code)

			// Indices: exact 1-minimality on ascending index subset.
			mut ri := ddmin_indices(n, cfg_cache, law_ddmin_scattered_indices, &sp_i) or {
				rb1.destroy()
				rb2.destroy()
				rb3.destroy()
				unsafe {
					inp.free()
					targets.free()
				}
				errors.destroy_error(err)
				assert false
				return
			}
			assert ri.status == .minimized_one_minimal && ri.is_one_minimal
			assert ri.minimized_len == targets.len
			for i := 0; i < targets.len; i++ {
				assert ri.witness[i] == targets[i]
			}
			assert oracle_verify_one_minimal_indices(ri.witness, law_ddmin_scattered_indices,
				&sp_i, sp_i.code)

			rb1.destroy()
			rb2.destroy()
			rb3.destroy()
			ri.destroy()
			unsafe {
				inp.free()
				targets.free()
			}
		}
	}

	// Non-monotonic interference [C, ., ., A, ., ., C] shrinks past local [C, A, C] down to [A].
	mut nm := []u8{len: 7, init: u8(`.`)}
	nm[0] = u8(`C`)
	nm[3] = u8(`A`)
	nm[6] = u8(`C`)
	defer {
		unsafe { nm.free() }
	}
	mut r_nm := ddmin_bytes(nm, DdminConfig{
		max_evals:         256
		max_steps:         64
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 64
		max_cache_bytes:   4096
	}, law_ddmin_non_monotonic, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		r_nm.destroy()
	}
	assert r_nm.status == .minimized_one_minimal && r_nm.is_one_minimal
	assert r_nm.minimized_len == 1 && r_nm.witness[0] == u8(`A`)
	assert oracle_verify_one_minimal_bytes(r_nm.witness, law_ddmin_non_monotonic, unsafe { nil },
		717)
}
