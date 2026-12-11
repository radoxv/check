module main

import base.errors
import check.numerics
import drift_v
import math
import x.json2

fn when_f64_num(ctx &drift_v.DriftContext, case_id string, key string) !f64 {
	v := ctx.when_any(case_id, key)!
	return match v {
		f64 { v }
		i64 { f64(v) }
		int { f64(v) }
		else { error('when."${key}" is not a number') }
	}
}

fn when_f64_array(ctx &drift_v.DriftContext, case_id string, key string) ![]f64 {
	v := ctx.when_any(case_id, key)!
	if v is []json2.Any {
		mut out := []f64{cap: v.len}
		for elem in v {
			match elem {
				f64 { out << elem }
				i64 { out << f64(elem) }
				int { out << f64(elem) }
				else {
					unsafe { out.free() }
					return error('array element in "${key}" is not a number')
				}
			}
		}
		return out
	}
	return error('when."${key}" is not an array')
}

fn parse_hex16_u64(s string) !u64 {
	if s.len != 16 {
		return error('expected 16 hex chars, got ${s.len}')
	}
	mut val := u64(0)
	for i in 0 .. 16 {
		b := s[i]
		nib := if b >= `0` && b <= `9` {
			int(b - `0`)
		} else if b >= `a` && b <= `f` {
			int(b - `a` + 10)
		} else if b >= `A` && b <= `F` {
			int(b - `A` + 10)
		} else {
			return error('invalid hex char')
		}
		val = (val << 4) | u64(nib)
	}
	return val
}

fn meta_transform_plus_one(x f64, _ voidptr) !f64 {
	return x + 1.0
}

fn meta_eval_negate(x f64, _ voidptr) !f64 {
	return -x
}

fn run_numerics_case(mut ctx drift_v.DriftContext, case_id string) ! {
	op := ctx.when_str(case_id, 'operation')!
	mut ok := true
	mut err_code := ''
	mut category := ''
	mut status := ''
	mut reason := ''
	mut int_out := i64(0)
	mut int_sec := i64(0)
	mut float_out := 0.0
	mut float_sec := 0.0
	mut bool_out := false
	mut bool_sec := false
	mut text_out := ''
	mut hex_out := ''
	mut witness_ids := []json2.Any{}
	mut observed_writes := []string{}
	mut out_before := ''
	mut out_after := ''

	match op {
		'unset_mode' {
			a := when_f64_num(ctx, case_id, 'float_input')!
			b := when_f64_num(ctx, case_id, 'float_arg')!
			if _ := numerics.compare(a, b, numerics.tol_exact(), numerics.NumericMode{}) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'invalid_tolerance' {
			ftol := when_f64_num(ctx, case_id, 'float_tol')!
			if _ := numerics.tol_abs(ftol) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'ulp_cross_zero' {
			h1 := parse_hex16_u64(ctx.when_str(case_id, 'text_arg')!)!
			h2 := parse_hex16_u64(ctx.when_str(case_id, 'text_secondary')!)!
			a := math.f64_from_bits(h1)
			b := math.f64_from_bits(h2)
			d := numerics.ulp_distance_f64(a, b, numerics.strict_ieee_mode())!
			hex_out = '${d.distance:016x}'
			bool_out = d.valid && d.crosses_zero && d.domain == .cross_zero_finite
		}
		'signed_zero_modes' {
			h1 := parse_hex16_u64(ctx.when_str(case_id, 'text_arg')!)!
			h2 := parse_hex16_u64(ctx.when_str(case_id, 'text_secondary')!)!
			a := math.f64_from_bits(h1)
			b := math.f64_from_bits(h2)
			r_strict := numerics.compare(a, b, numerics.tol_exact(), numerics.strict_ieee_mode())!
			ignore_mode := numerics.NumericMode{
				nan_policy:       .never_equal
				inf_policy:       .exact_signed_inf
				signed_zero:      .ignore_sign
				subnormal_policy: .ieee_exact
			}
			r_ignore := numerics.compare(a, b, numerics.tol_exact(), ignore_mode)!
			reason = r_strict.reason.str()
			bool_out = r_strict.passed
			bool_sec = r_ignore.passed
		}
		'nan_inf_policies' {
			h1 := parse_hex16_u64(ctx.when_str(case_id, 'text_arg')!)!
			h2 := parse_hex16_u64(ctx.when_str(case_id, 'text_secondary')!)!
			nan1 := math.f64_from_bits(h1)
			nan2 := math.f64_from_bits(h2)
			if _ := numerics.compare(nan1, nan2, numerics.tol_exact(), numerics.reject_non_finite_mode()) {
			} else {
				int_out = i64(errors.code_of(err))
				errors.destroy_error(err)
			}
			r_strict := numerics.compare(nan1, nan2, numerics.tol_exact(), numerics.strict_ieee_mode())!
			r_allow := numerics.compare(nan1, nan2, numerics.tol_exact(), numerics.allow_nan_equal_mode())!
			r_inf := numerics.compare(math.inf(1), math.inf(-1), numerics.tol_exact(),
				numerics.strict_ieee_mode())!
			bool_out = !r_strict.passed && r_strict.reason == .nan_mismatch && r_allow.passed
			bool_sec = !r_inf.passed && r_inf.reason == .inf_mismatch
		}
		'subnormal_ftz_vs_exact' {
			h1 := parse_hex16_u64(ctx.when_str(case_id, 'text_arg')!)!
			h2 := parse_hex16_u64(ctx.when_str(case_id, 'text_secondary')!)!
			a := math.f64_from_bits(h1)
			b := math.f64_from_bits(h2)
			ftz_strict := numerics.NumericMode{
				nan_policy:       .never_equal
				inf_policy:       .exact_signed_inf
				signed_zero:      .strict_sign
				subnormal_policy: .flush_to_zero
			}
			r_ftz := numerics.compare(a, b, numerics.tol_exact(), ftz_strict)!
			r_exact := numerics.compare(a, b, numerics.tol_exact(), numerics.strict_ieee_mode())!
			bool_out = r_ftz.passed
			bool_sec = r_exact.passed
		}
		'extreme_finite_overflow' {
			a := when_f64_num(ctx, case_id, 'float_input')!
			b := when_f64_num(ctx, case_id, 'float_arg')!
			ftol := when_f64_num(ctx, case_id, 'float_tol')!
			tol := numerics.tol_rel(ftol, .max_abs)!
			rep := numerics.compare(a, b, tol, numerics.strict_ieee_mode())!
			reason = rep.reason.str()
			bool_out = rep.passed
			bool_sec = math.is_finite(rep.rel_err) && math.abs(rep.rel_err - 2.0) < 1e-12
		}
		'compare_slices_scaled_stats' {
			sa := when_f64_array(ctx, case_id, 'samples')!
			sb := when_f64_array(ctx, case_id, 'samples_b')!
			defer {
				unsafe {
					sa.free()
					sb.free()
				}
			}
			ftol := when_f64_num(ctx, case_id, 'float_tol')!
			la := numerics.new_backend_label('actual')!
			lr := numerics.new_backend_label('ref')!
			tol := numerics.tol_abs(ftol)!
			rep := numerics.compare_slices(sa, sb, tol, numerics.strict_ieee_mode(),
				la, lr)!
			int_out = i64(rep.worst_index)
			int_sec = i64(rep.failed_count)
			bool_out = rep.passed
			bool_sec = math.is_finite(rep.mean_abs_err) && math.is_finite(rep.rms_err)
				&& rep.mean_abs_err > 0.0 && rep.rms_err > 0.0
		}
		'oracle_cancellation' {
			s := when_f64_array(ctx, case_id, 'samples')!
			ones := []f64{len: s.len, init: 1.0}
			defer {
				unsafe {
					s.free()
					ones.free()
				}
			}
			float_out = numerics.oracle_sum_f64(s, .propagate)!
			float_sec = numerics.oracle_dot_f64(s, ones, .propagate)!
		}
		'ill_cond_and_metamorphic' {
			buf_len := int(ctx.when_int(case_id, 'int_input')!)
			sa := when_f64_array(ctx, case_id, 'samples')!
			mut buf := []f64{len: buf_len, init: 42.0}
			defer {
				unsafe {
					sa.free()
					buf.free()
				}
			}
			out_before = '${buf[0]}'
			if _ := numerics.ill_conditioned_corpus_into(.catastrophic_cancellation, mut buf) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			out_after = '${buf[0]}'
			mrep := numerics.check_metamorphic_f64(sa, meta_transform_plus_one, meta_eval_negate,
				.monotone_non_decreasing_strict, numerics.tol_exact(), numerics.strict_ieee_mode(),
				unsafe { nil })!
			reason = mrep.worst_reason.str()
			bool_out = mrep.passed
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut frame_map := map[string]json2.Any{}
	if 'state' !in observed_writes {
		frame_map['state'] = json2.Any(0)
	}
	if 'out' !in observed_writes {
		if out_before != '' || out_after != '' {
			mut out_f := map[string]json2.Any{}
			out_f['before'] = json2.Any(out_before)
			out_f['after'] = json2.Any(out_after)
			frame_map['out'] = json2.Any(out_f)
		} else {
			frame_map['out'] = json2.Any(0)
		}
	}
	if frame_map.len > 0 {
		frame_json := json2.Any(frame_map).json_str()
		defer {
			unsafe {
				frame_json.free()
				if out_before != '' {
					out_before.free()
				}
				if out_after != '' {
					out_after.free()
				}
			}
		}
		ctx.check_frame(case_id, frame_json)!
	}

	mut obs_map := map[string]json2.Any{}
	obs_map['ok'] = json2.Any(ok)
	obs_map['error_code'] = json2.Any(err_code)
	obs_map['category'] = json2.Any(category)
	obs_map['status'] = json2.Any(status)
	obs_map['reason'] = json2.Any(reason)
	obs_map['int_output'] = json2.Any(int_out)
	obs_map['int_secondary'] = json2.Any(int_sec)
	obs_map['float_output'] = json2.Any(float_out)
	obs_map['float_secondary'] = json2.Any(float_sec)
	obs_map['bool_output'] = json2.Any(bool_out)
	obs_map['bool_secondary'] = json2.Any(bool_sec)
	obs_map['text_output'] = json2.Any(text_out)
	obs_map['hex_output'] = json2.Any(hex_out)
	obs_map['witness_ids'] = json2.Any(witness_ids)
	obs := json2.Any(obs_map).json_str()
	defer {
		unsafe {
			obs.free()
			if err_code != '' {
				err_code.free()
			}
			if hex_out != '' {
				hex_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_check_numerics_contract() ! {
	cases := [
		'unset-mode-fails-closed',
		'invalid-tolerance-fails-closed',
		'ulp-distance-exact-cross-zero-hex',
		'signed-zero-strict-vs-ignore-policy',
		'nan-and-inf-policies-exhaustive',
		'subnormal-ftz-preserves-sign',
		'overflow-safe-extreme-finite-compare',
		'compare-slices-scaled-mean-rms-and-worst-index',
		'oracle-sum-and-dot-recover-cancellation',
		'ill-cond-small-buf-atomic-and-metamorphic-strict',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'check-numerics'
		test:     'tools.drift.tests.check_numerics_drift_test#test_check_numerics_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_numerics_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
