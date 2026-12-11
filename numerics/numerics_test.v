module numerics

import base.errors
import math

fn oracle_identity(x f64, _ voidptr) !f64 {
	return x
}

fn oracle_approx_square(x f64, _ voidptr) !f64 {
	return x * x + 1.0e-12
}

fn oracle_exact_square(x f64, _ voidptr) !f64 {
	return x * x
}

fn transform_add_one(x f64, _ voidptr) !f64 {
	return x + 1.0
}

fn eval_drop_from_two_to_one(x f64, _ voidptr) !f64 {
	if x > 1.5 {
		return 1.0
	}
	return 2.0
}

fn eval_returns_nan(x f64, _ voidptr) !f64 {
	if x > 1.5 {
		return math.nan()
	}
	return 1.0
}

fn test_unset_mode_and_zero_values_fail_closed() {
	zero_rep := CompareReport{}
	assert !zero_rep.passed
	assert zero_rep.reason == .unset

	tol := tol_exact()
	mut code := 0
	if _ := compare(1.0, 1.0, tol, NumericMode{}) {
		assert false
	} else {
		code = errors.code_of(err)
		assert errors.category_of(err) == .invalid_input
		errors.destroy_error(err)
	}
	assert code == err_invalid_mode

	mut partial := NumericMode{
		nan_policy:  .never_equal
		inf_policy:  .exact_signed_inf
		signed_zero: .strict_sign
	}
	mut pcode := 0
	if _ := partial.validate() {
		assert false
	} else {
		pcode = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert pcode == err_invalid_mode
}

fn test_invalid_tolerance_fails_closed() {
	mut c1 := 0
	if _ := (Tolerance{}).validate() {
		assert false
	} else {
		c1 = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c1 == err_invalid_tolerance

	mut c2 := 0
	if _ := tol_abs(-0.01) {
		assert false
	} else {
		c2 = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c2 == err_invalid_tolerance

	mut c3 := 0
	if _ := tol_rel(0.1, .unset) {
		assert false
	} else {
		c3 = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c3 == err_invalid_tolerance

	bad_non_rel := Tolerance{
		rule:      .abs_only
		rel_scale: .max_abs
		abs_tol:   1.0e-6
	}
	mut c4 := 0
	if _ := bad_non_rel.validate() {
		assert false
	} else {
		c4 = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c4 == err_invalid_tolerance

	bad_unused := Tolerance{
		rule:    .ulp_only
		abs_tol: 1.0e-9
	}
	mut c5 := 0
	if _ := bad_unused.validate() {
		assert false
	} else {
		c5 = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c5 == err_invalid_tolerance
}

fn test_ulp_distance_hex_and_f32_native_bits() {
	mode := strict_ieee_mode()
	neg_min := math.f64_from_bits(u64(0x8000_0000_0000_0001))
	pos_min := math.f64_from_bits(u64(0x0000_0000_0000_0001))
	d := ulp_distance_f64(neg_min, pos_min, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d.valid
	assert d.distance == 2
	assert d.crosses_zero
	assert d.domain == .cross_zero_finite

	neg_zero := math.f64_from_bits(u64(0x8000_0000_0000_0000))
	pos_zero := math.f64_from_bits(u64(0x0000_0000_0000_0000))
	dz := ulp_distance_f64(neg_zero, pos_zero, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert dz.valid
	assert dz.distance == 0
	assert dz.signed_zero_diff
	assert !dz.crosses_zero

	f32_a := math.f32_from_bits(u32(0x3f80_0000))
	f32_b := math.f32_from_bits(u32(0x3f80_0001))
	d32 := ulp_distance_f32(f32_a, f32_b, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert d32.valid
	assert d32.distance == 1

	tol_u1 := tol_ulp(1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_ok := compare_f32(f32_a, f32_b, tol_u1, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_ok.passed
	assert rep_ok.ulp.distance == 1

	rep_fail := compare_f32(f32_a, f32_b, tol_exact(), mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !rep_fail.passed
	assert rep_fail.reason == .exact_bits_mismatch
}

fn test_signed_zero_strict_vs_ignore() {
	neg_zero := math.f64_from_bits(u64(0x8000_0000_0000_0000))
	pos_zero := math.f64_from_bits(u64(0x0000_0000_0000_0000))

	big_abs := tol_abs(1.0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_strict := compare(neg_zero, pos_zero, big_abs, strict_ieee_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_strict.passed
	assert r_strict.reason == .signed_zero_mismatch

	r_ignore := compare(neg_zero, pos_zero, tol_exact(), allow_nan_equal_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_ignore.passed
	assert r_ignore.reason == .none_ok
	assert r_ignore.ulp.signed_zero_diff
}

fn test_nan_and_inf_policies() {
	qnan_pos := math.f64_from_bits(u64(0x7ff8_0000_0000_0001))
	qnan_neg := math.f64_from_bits(u64(0xfff8_0000_0000_0002))

	mut rej_code := 0
	if _ := compare(qnan_pos, qnan_neg, tol_exact(), reject_non_finite_mode()) {
		assert false
	} else {
		rej_code = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert rej_code == err_non_finite_rejected

	r_never := compare(qnan_pos, qnan_neg, tol_exact(), strict_ieee_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_never.passed
	assert r_never.reason == .nan_mismatch

	r_eq := compare(qnan_pos, qnan_neg, tol_exact(), allow_nan_equal_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_eq.passed
	assert r_eq.reason == .none_ok

	r_inf_ok := compare(math.inf(1), math.inf(1), tol_exact(), strict_ieee_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_inf_ok.passed

	r_inf_bad := compare(math.inf(1), math.inf(-1), tol_exact(), strict_ieee_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_inf_bad.passed
	assert r_inf_bad.reason == .inf_mismatch
}

fn test_subnormal_ftz_preserves_sign() {
	neg_sub := math.f64_from_bits(u64(0x8000_0000_0000_0001))
	neg_zero := math.f64_from_bits(u64(0x8000_0000_0000_0000))
	pos_zero := math.f64_from_bits(u64(0x0000_0000_0000_0000))

	ftz_strict := NumericMode{
		nan_policy:       .never_equal
		inf_policy:       .exact_signed_inf
		signed_zero:      .strict_sign
		subnormal_policy: .flush_to_zero
	}
	r_same := compare(neg_sub, neg_zero, tol_exact(), ftz_strict) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_same.passed

	r_diff := compare(neg_sub, pos_zero, tol_exact(), ftz_strict) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_diff.passed
	assert r_diff.reason == .signed_zero_mismatch

	r_exact := compare(neg_sub, neg_zero, tol_exact(), strict_ieee_mode()) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_exact.passed
	assert r_exact.reason == .exact_bits_mismatch
}

fn test_overflow_safe_extreme_finite_compare() {
	mode := strict_ieee_mode()
	t_fail := tol_rel(1.5, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t_pass := tol_rel(2.0, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r1 := compare(1.5e308, -1.5e308, t_fail, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r1.passed
	assert r1.reason == .rel_exceeded
	assert r1.rel_err == 2.0

	r2 := compare(-1.5e308, 1.5e308, t_fail, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r2.passed
	assert r2.reason == .rel_exceeded

	r3 := compare(1.5e308, -1.5e308, t_pass, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r3.passed

	t_plus_fail := tol_abs_plus_rel(1.0, 1.5, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r4 := compare(1.5e308, -1.5e308, t_plus_fail, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r4.passed
	assert r4.reason == .rel_exceeded

	t_ref := tol_rel(0.1, .reference_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_zero_scale := compare(1.0, 0.0, t_ref, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !r_zero_scale.passed
	assert r_zero_scale.reason == .rel_exceeded
	assert math.is_inf(r_zero_scale.rel_err, 1)
}

fn test_compare_slices_scaled_stats_and_oracle() {
	mode := strict_ieee_mode()
	b_act := new_backend_label('cand_f64') or {
		errors.destroy_error(err)
		assert false
		return
	}
	b_ref := new_backend_label('ref_f64') or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert b_act.is_valid()
	assert b_act.len() == 8
	assert b_act.equals_str('cand_f64')

	mut lbl_buf := []u8{len: 4}
	defer {
		unsafe { lbl_buf.free() }
	}
	mut b_code := 0
	if _ := b_act.copy_into(mut lbl_buf) {
		assert false
	} else {
		b_code = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert b_code == err_buffer_too_small

	mut a := [0.0, 1.0e308]
	mut r := [0.0, 0.0]
	defer {
		unsafe {
			a.free()
			r.free()
		}
	}
	tol := tol_abs(1.0) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep := compare_slices(a, r, tol, mode, b_act, b_ref) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !rep.passed
	assert rep.worst_index == 1
	assert rep.passed_count == 1
	assert rep.failed_count == 1
	assert rep.mean_abs_err == 5.0e307
	assert math.abs(rep.rms_err - 7.071067811865476e307) <= 1.0e293

	oracle := new_oracle(b_ref, oracle_exact_square, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert oracle.is_valid()
	mut inputs := [1.0, 2.0, 3.0]
	defer {
		unsafe { inputs.free() }
	}
	tol_loose := tol_abs(1.0e-9) or {
		errors.destroy_error(err)
		assert false
		return
	}
	orep := compare_with_oracle(inputs, oracle_approx_square, unsafe { nil }, b_act,
		oracle, tol_loose, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert orep.passed
	assert orep.total_count == 3

	mut bad_oracle_code := 0
	if _ := compare_with_oracle(inputs, oracle_identity, unsafe { nil }, b_act, Oracle{},
		tol_loose, mode) {
		assert false
	} else {
		bad_oracle_code = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert bad_oracle_code == err_invalid_oracle
}

struct OracleCallCounts {
mut:
	actual_calls int
	oracle_calls int
}

fn counting_actual_fn(x f64, ud voidptr) !f64 {
	mut cnt := unsafe { &OracleCallCounts(ud) }
	cnt.actual_calls++
	return x
}

fn counting_oracle_fn(x f64, ud voidptr) !f64 {
	mut cnt := unsafe { &OracleCallCounts(ud) }
	cnt.oracle_calls++
	return if x == 0.0 { 0.0 } else { 0.0 }
}

fn ftz_min_normal_fn(_ f64, ud voidptr) !f64 {
	mut cnt := unsafe { &OracleCallCounts(ud) }
	cnt.actual_calls++
	return math.f64_from_bits(u64(0x0010_0000_0000_0000))
}

fn ftz_max_subnormal_fn(_ f64, ud voidptr) !f64 {
	mut cnt := unsafe { &OracleCallCounts(ud) }
	cnt.oracle_calls++
	return math.f64_from_bits(u64(0x000f_ffff_ffff_ffff))
}

fn test_single_pass_oracle_ftz_and_extreme_aggregates() {
	mode := strict_ieee_mode()
	ftz_mode := NumericMode{
		nan_policy:       .never_equal
		inf_policy:       .exact_signed_inf
		signed_zero:      .strict_sign
		subnormal_policy: .flush_to_zero
	}
	b_act := new_backend_label('cand_f64') or {
		errors.destroy_error(err)
		assert false
		return
	}
	b_ref := new_backend_label('ref_f64') or {
		errors.destroy_error(err)
		assert false
		return
	}
	tol := tol_abs(1.0) or {
		errors.destroy_error(err)
		assert false
		return
	}

	min_normal := math.f64_from_bits(u64(0x0010_0000_0000_0000))
	max_subnormal := math.f64_from_bits(u64(0x000f_ffff_ffff_ffff))

	mut s_act := [min_normal]
	mut s_ref := [max_subnormal]
	defer {
		unsafe {
			s_act.free()
			s_ref.free()
		}
	}
	s_ftz := compare_slices(s_act, s_ref, tol, ftz_mode, b_act, b_ref) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert s_ftz.passed
	assert s_ftz.max_abs_err == min_normal
	assert s_ftz.mean_abs_err == min_normal
	assert s_ftz.rms_err == min_normal

	mut ftz_counts := OracleCallCounts{}
	ftz_oracle := new_oracle(b_ref, ftz_max_subnormal_fn, unsafe { &ftz_counts }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut ftz_in := [0.0]
	defer {
		unsafe { ftz_in.free() }
	}
	o_ftz := compare_with_oracle(ftz_in, ftz_min_normal_fn, unsafe { &ftz_counts }, b_act,
		ftz_oracle, tol, ftz_mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert o_ftz.passed
	assert o_ftz.max_abs_err == min_normal
	assert o_ftz.mean_abs_err == min_normal
	assert o_ftz.rms_err == min_normal
	assert ftz_counts.actual_calls == 1
	assert ftz_counts.oracle_calls == 1

	mut ext_counts := OracleCallCounts{}
	ext_oracle := new_oracle(b_ref, counting_oracle_fn, unsafe { &ext_counts }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut ext_in := [0.0, 1.0e308]
	defer {
		unsafe { ext_in.free() }
	}
	o_ext := compare_with_oracle(ext_in, counting_actual_fn, unsafe { &ext_counts },
		b_act, ext_oracle, tol, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !o_ext.passed
	assert o_ext.mean_abs_err == 5.0e307
	rms_ulp := ulp_distance_f64(o_ext.rms_err, 7.071067811865476e307, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rms_ulp.valid && rms_ulp.distance <= 1
	assert ext_counts.actual_calls == ext_in.len
	assert ext_counts.oracle_calls == ext_in.len
}

fn test_oracle_sum_dot_corpus_and_metamorphic() {
	mut vals := [1.0e16, 1.0, -1.0e16]
	mut ones := [1.0, 1.0, 1.0]
	defer {
		unsafe {
			vals.free()
			ones.free()
		}
	}
	s := oracle_sum_f64(vals, .reject) or {
		errors.destroy_error(err)
		assert false
		return
	}
	d := oracle_dot_f64(vals, ones, .reject) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert s == 1.0
	assert d == 1.0

	mut small_buf := [999.0]
	defer {
		unsafe { small_buf.free() }
	}
	mut c_small := 0
	if _ := ill_conditioned_corpus_into(.catastrophic_cancellation, mut small_buf) {
		assert false
	} else {
		c_small = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert c_small == err_buffer_too_small
	assert small_buf[0] == 999.0

	mut corpus := []f64{len: 8}
	defer {
		unsafe { corpus.free() }
	}
	n := ill_conditioned_corpus_into(.subnormal_ladder, mut corpus) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n == 8

	mode := strict_ieee_mode()
	empty := []f64{}
	mut e_code := 0
	if _ := check_metamorphic_f64(empty, transform_add_one, oracle_identity, .monotone_non_decreasing_strict,
		tol_exact(), mode, unsafe { nil }) {
		assert false
	} else {
		e_code = errors.code_of(err)
		errors.destroy_error(err)
	}
	assert e_code == err_empty_input

	mut inp := [1.0]
	defer {
		unsafe { inp.free() }
	}
	m_drop := check_metamorphic_f64(inp, transform_add_one, eval_drop_from_two_to_one,
		.monotone_non_decreasing_strict, tol_exact(), mode, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !m_drop.passed
	assert m_drop.worst_reason == .order_violated
	assert m_drop.worst_base == 2.0
	assert m_drop.worst_transformed == 1.0

	m_nan := check_metamorphic_f64(inp, transform_add_one, eval_returns_nan, .monotone_non_decreasing_strict,
		tol_exact(), mode, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !m_nan.passed
	assert m_nan.worst_reason == .nan_mismatch
}

fn test_abs_or_rel_disjunction_and_rel_scale_distinction() {
	mode := strict_ieee_mode()
	t_or := tol_abs_or_rel(0.5, 0.3, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t_plus := tol_abs_plus_rel(0.5, 0.3, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t_abs := tol_abs(0.5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t_rel := tol_rel(0.3, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}

	// |1.0 - 2.0| = 1.0 exceeds max(0.5, 0.3 * 2.0 = 0.6), yet <= 0.5 + 0.6 = 1.1.
	r_or := compare(1.0, 2.0, t_or, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_plus := compare(1.0, 2.0, t_plus, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_abs := compare(1.0, 2.0, t_abs, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_rel := compare(1.0, 2.0, t_rel, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_or.passed == (r_abs.passed || r_rel.passed)
	assert !r_or.passed
	assert r_plus.passed

	// |1.0 - 1.75| = 0.75 exceeds abs_tol=0.5 yet <= rel_tol * 1.75 = 0.875 => passes.
	t_or_pass := tol_abs_or_rel(0.5, 0.5, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	r_or_pass := compare(1.0, 1.75, t_or_pass, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_or_pass.passed

	// RelScale distinction: actual=2.0, ref=1.0, rel_tol=0.6 => max_abs passes, reference_abs fails.
	t_max := tol_rel(0.6, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	t_ref := tol_rel(0.6, .reference_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_max := compare(2.0, 1.0, t_max, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	c_ref := compare(2.0, 1.0, t_ref, mode) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert c_max.passed
	assert !c_ref.passed
}
