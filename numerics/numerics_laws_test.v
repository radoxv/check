module numerics

import base.errors
import math

fn eval_cos(x f64, _ voidptr) !f64 {
	return math.cos(x)
}

fn eval_sin(x f64, _ voidptr) !f64 {
	return math.sin(x)
}

fn transform_negate(x f64, _ voidptr) !f64 {
	return -x
}

fn eval_buggy_cos(x f64, _ voidptr) !f64 {
	if x < 0.0 && math.abs(x + 1.5) < 0.1 {
		return math.cos(x) + 0.25
	}
	return math.cos(x)
}

fn test_law_ulp_lattice_and_nextafter_oracle() {
	mode := strict_ieee_mode()
	anchors := [
		0.0,
		1.0,
		-1.0,
		1.0e-12,
		-1.0e-12,
		1.0e100,
		math.f64_from_bits(u64(0x0000_0000_0000_0001)),
		math.f64_from_bits(u64(0x8000_0000_0000_0005)),
	]!
	for a in anchors {
		d_self := ulp_distance_f64(a, a, mode) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert d_self.valid
		assert d_self.distance == 0

		mut cur := a
		for k := u64(1); k <= 7; k++ {
			cur = math.nextafter(cur, math.inf(1))
			d1 := ulp_distance_f64(a, cur, mode) or {
				errors.destroy_error(err)
				assert false
				return
			}
			d2 := ulp_distance_f64(cur, a, mode) or {
				errors.destroy_error(err)
				assert false
				return
			}
			assert d1.valid && d2.valid
			assert d1.distance == d2.distance
			assert d1.distance == k
		}
	}
}

fn test_law_cartesian_special_value_truth_table() {
	nan_pols := [NanMatchPolicy.reject, .never_equal, .equal_any_nan]!
	inf_pols := [InfMatchPolicy.reject, .exact_signed_inf]!
	zero_pols := [SignedZeroPolicy.ignore_sign, .strict_sign]!
	sub_pols := [SubnormalPolicy.ieee_exact, .flush_to_zero]!

	pos_zero := math.f64_from_bits(u64(0x0000_0000_0000_0000))
	neg_zero := math.f64_from_bits(u64(0x8000_0000_0000_0000))
	qnan_a := math.f64_from_bits(u64(0x7ff8_0000_0000_0001))
	qnan_b := math.f64_from_bits(u64(0xfff8_0000_0000_0002))
	pos_inf := math.inf(1)
	neg_inf := math.inf(-1)
	min_sub := math.f64_from_bits(u64(0x0000_0000_0000_0001))

	for np in nan_pols {
		for ip in inf_pols {
			for zp in zero_pols {
				for sp in sub_pols {
					mode := NumericMode{
						nan_policy:       np
						inf_policy:       ip
						signed_zero:      zp
						subnormal_policy: sp
					}
					// NaN vs NaN
					if np == .reject {
						mut got := 0
						if _ := compare(qnan_a, qnan_b, tol_exact(), mode) {
							assert false
						} else {
							got = errors.code_of(err)
							errors.destroy_error(err)
						}
						assert got == err_non_finite_rejected
					} else {
						r := compare(qnan_a, qnan_b, tol_exact(), mode) or {
							errors.destroy_error(err)
							assert false
							return
						}
						assert r.passed == (np == .equal_any_nan)
					}
					// +Inf vs -Inf
					if ip == .reject {
						mut got := 0
						if _ := compare(pos_inf, neg_inf, tol_exact(), mode) {
							assert false
						} else {
							got = errors.code_of(err)
							errors.destroy_error(err)
						}
						assert got == err_non_finite_rejected
					} else {
						r := compare(pos_inf, neg_inf, tol_exact(), mode) or {
							errors.destroy_error(err)
							assert false
							return
						}
						assert !r.passed
						assert r.reason == .inf_mismatch
					}
					// +0.0 vs -0.0
					rz := compare(pos_zero, neg_zero, tol_exact(), mode) or {
						errors.destroy_error(err)
						assert false
						return
					}
					assert rz.passed == (zp == .ignore_sign)
					// +min_subnormal vs +0.0
					rs := compare(min_sub, pos_zero, tol_exact(), mode) or {
						errors.destroy_error(err)
						assert false
						return
					}
					assert rs.passed == (sp == .flush_to_zero)
				}
			}
		}
	}
}

fn test_law_tolerance_monotonicity_and_compensated_cancellation() {
	mode := strict_ieee_mode()
	pairs_a := [1.5e308, 1.0, 1.0e10, 1.0e-20]!
	pairs_b := [-1.5e308, 1.0 + 1.0e-6, 1.0e10 + 1.0e2, 0.0]!
	tight := tol_abs_plus_rel(1.0e-12, 1.0e-12, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	loose := tol_abs_plus_rel(1.0e-4, 3.0, .max_abs) or {
		errors.destroy_error(err)
		assert false
		return
	}
	for i := 0; i < pairs_a.len; i++ {
		rt := compare(pairs_a[i], pairs_b[i], tight, mode) or {
			errors.destroy_error(err)
			assert false
			return
		}
		rl := compare(pairs_a[i], pairs_b[i], loose, mode) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if rt.passed {
			assert rl.passed
		}
	}

	// Compensated cancellation recovery
	mut csum_in := [1.0e16, 1.0, -1.0e16, 2.0e16, 3.0, -2.0e16]
	defer {
		unsafe { csum_in.free() }
	}
	s := oracle_sum_f64(csum_in, .reject) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert s == 4.0
}

fn test_law_metamorphic_identities_and_bug_detection() {
	mode := strict_ieee_mode()
	tol := tol_abs(1.0e-12) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut xs := [0.1, 0.5, 1.0, 1.5, 2.3]
	defer {
		unsafe { xs.free() }
	}
	even_rep := check_metamorphic_f64(xs, transform_negate, eval_cos, .equal, tol, mode,
		unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert even_rep.passed

	odd_rep := check_metamorphic_f64(xs, transform_negate, eval_sin, .negated, tol, mode,
		unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert odd_rep.passed

	bug_rep := check_metamorphic_f64(xs, transform_negate, eval_buggy_cos, .equal, tol,
		mode, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert !bug_rep.passed
	assert bug_rep.worst_index == 3
}
