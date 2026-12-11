module main

import base.errors
import check
import drift_v
import kernels.random
import x.json2

fn prop_threshold_i64(value i64, user_data voidptr) check.Verdict {
	thresh := unsafe { &i64(user_data) }
	if value >= *thresh {
		return check.verdict_fail(700)
	}
	return check.verdict_pass()
}

fn prop_unset_i64(_ i64, _ voidptr) check.Verdict {
	return check.Verdict{}
}

fn gen_i64_0_1000(mut rng random.Rng, _ int, _ voidptr) !i64 {
	return check.sample_i64(mut rng, 0, 1000, check.uniform_bias())
}

fn shrink_i64_zero(current i64, attempt int, _ voidptr) ?i64 {
	return check.shrink_i64_toward(current, 0, attempt)
}

struct CoreModelCfg {
	threshold int
	vacuous   bool
}

struct CoreModel {
	threshold int
	vacuous   bool
}

struct CoreSut {
mut:
	count int
}

fn core_model_init(_ check.Seed, user_data voidptr) !(CoreModel, CoreSut) {
	cfg := unsafe { &CoreModelCfg(user_data) }
	return CoreModel{
		threshold: cfg.threshold
		vacuous:   cfg.vacuous
	}, CoreSut{
		count: 0
	}
}

fn core_model_gen(mut rng random.Rng, _ &CoreModel, step int, _ voidptr) !int {
	_ = rng.next_u64()!
	return if step % 2 == 0 { 0 } else { 1 }
}

fn core_model_step(mut m CoreModel, mut s CoreSut, cmd int, _ voidptr) check.StepResult {
	if m.vacuous {
		return check.StepResult{
			outcome: .rejected
		}
	}
	s.count += cmd
	if s.count >= m.threshold {
		return check.StepResult{
			outcome:      .mismatch
			failure_code: 801
		}
	}
	return check.StepResult{
		outcome: .accepted
	}
}

fn core_model_destroy(_ &CoreModel, _ &CoreSut, _ voidptr) {}

fn u64_dist_i64(a i64, b i64) u64 {
	return if a > b { u64(a) - u64(b) } else { u64(b) - u64(a) }
}

fn run_core_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
	mut state_before := ''
	mut state_after := ''

	match op {
		'seed_roundtrip_split' {
			raw := ctx.when_str(case_id, 'text_arg')!
			seed := check.parse_seed(raw)!
			mut buf := []u8{len: check.seed_text_max_len}
			defer {
				unsafe { buf.free() }
			}
			n := seed.format_hex_into(mut buf)!
			text_out = buf[..n].bytestr()
			left, right := seed.split()!
			d0 := seed.derive(0)!
			d1 := seed.derive(1)!
			bool_out = left.lo() != right.lo() || left.hi() != right.hi()
			bool_sec = (left.lo() != d0.lo() || left.hi() != d0.hi())
				&& (right.lo() != d0.lo() || right.hi() != d0.hi())
				&& (d0.lo() != d1.lo() || d0.hi() != d1.hi())
			observed_writes = ['out']
		}
		'seed_zero_rng' {
			zero_seed := check.Seed{}
			if _ := zero_seed.rng() {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'seed_unset' {
			lo := u64(ctx.when_int(case_id, 'int_input')!)
			hi := u64(ctx.when_int(case_id, 'int_arg')!)
			if _ := check.new_seed(lo, hi, .unset) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'parse_seed_bad' {
			bad := ctx.when_str(case_id, 'text_arg')!
			if _ := check.parse_seed(bad) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'sample_i64_inverted_atomic' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			low := ctx.when_int(case_id, 'int_arg')!
			high := ctx.when_int(case_id, 'int_limit')!
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			mut r1 := s.rng()!
			mut r2 := s.rng()!
			if _ := check.sample_i64(mut r1, low, high, check.uniform_bias()) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			v1 := r1.next_u64()!
			v2 := r2.next_u64()!
			bool_out = v1 == v2
			state_before = '${v2:016x}'
			state_after = '${v1:016x}'
		}
		'sample_weighted_overflow' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			mut r1 := s.rng()!
			mut r2 := s.rng()!
			weights := [max_u64, u64(1)]
			if _ := check.sample_weighted_index(mut r1, weights) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			v1 := r1.next_u64()!
			v2 := r2.next_u64()!
			bool_out = v1 == v2
			state_before = '${v2:016x}'
			state_after = '${v1:016x}'
		}
		'shrink_min_i64' {
			target := ctx.when_int(case_id, 'int_input')!
			base_dist := u64_dist_i64(min_i64, target)
			mut strict_ok := true
			if c0 := check.shrink_i64_toward(min_i64, target, 0) {
				int_out = c0
				if u64_dist_i64(c0, target) >= base_dist {
					strict_ok = false
				}
			} else {
				strict_ok = false
			}
			for att in 1 .. 64 {
				if c := check.shrink_i64_toward(min_i64, target, att) {
					if u64_dist_i64(c, target) >= base_dist {
						strict_ok = false
					}
				}
			}
			bool_out = strict_ok
			bool_sec = check.shrink_i64_toward(target, target, 0) == none
		}
		'property_falsify_shrink' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			threshold := ctx.when_int(case_id, 'int_arg')!
			fail_code := int(ctx.when_int(case_id, 'int_limit')!)
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			gen := check.new_gen[i64](gen_i64_0_1000, unsafe { nil })!
			shrinker := check.new_shrinker[i64](shrink_i64_zero, unsafe { nil })!
			cfg := check.PropertyConfig{
				seed:                s
				cases:               100
				max_discards:        10
				min_size:            0
				max_size:            10
				shrink_policy:       .enabled
				shrink_match:        .same_failure_code
				max_shrink_steps:    64
				max_shrink_attempts: 256
				value_lifetime:      .value_pod
			}
			mut rep := check.run_property[i64](cfg, gen, prop_threshold_i64, shrinker,
				unsafe { nil }, voidptr(&threshold))!
			defer {
				rep.destroy()
			}
			status = rep.status.str()
			int_out = rep.counterexample
			int_sec = i64(rep.failure_code)
			bool_out = !rep.passed && rep.has_counterexample && rep.shrink_steps > 0
				&& rep.failure_code == fail_code
			observed_writes = ['state']
		}
		'property_unset_verdict' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			gen := check.new_gen[i64](gen_i64_0_1000, unsafe { nil })!
			mut invalid_cfg_rejected := false
			cfg_bad := check.PropertyConfig{
				seed:           s
				cases:          10
				max_discards:   0
				min_size:       0
				max_size:       1
				shrink_policy:  .disabled
				value_lifetime: .owned_drop
			}
			if _ := check.run_property[i64](cfg_bad, gen, prop_unset_i64, check.Shrinker[i64]{},
				unsafe { nil }, unsafe { nil }) {
			} else {
				invalid_cfg_rejected = errors.code_of(err) == 40001
				errors.destroy_error(err)
			}
			cfg := check.PropertyConfig{
				seed:           s
				cases:          10
				max_discards:   0
				min_size:       0
				max_size:       1
				shrink_policy:  .disabled
				value_lifetime: .value_pod
			}
			if _ := check.run_property[i64](cfg, gen, prop_unset_i64, check.Shrinker[i64]{},
				unsafe { nil }, unsafe { nil }) {
			} else {
				if invalid_cfg_rejected {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
				}
				errors.destroy_error(err)
			}
		}
		'model_shrink_and_vacuous' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			threshold := int(ctx.when_int(case_id, 'int_arg')!)
			steps_per_run := int(ctx.when_int(case_id, 'int_limit')!)
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			cfg_f := check.ModelConfig{
				seed:                s
				restarts:            2
				steps_per_run:       steps_per_run
				min_accepted_steps:  1
				shrink_policy:       .enabled
				shrink_match:        .same_failure_code
				max_shrink_steps:    16
				max_shrink_attempts: 64
			}
			m_cfg_f := CoreModelCfg{
				threshold: threshold
				vacuous:   false
			}
			mut rep_f := check.run_model[CoreModel, CoreSut, int](cfg_f, core_model_init,
				core_model_gen, core_model_step, core_model_destroy, voidptr(&m_cfg_f))!
			defer {
				rep_f.destroy()
			}
			cfg_v := check.ModelConfig{
				seed:               s
				restarts:           2
				steps_per_run:      steps_per_run
				min_accepted_steps: 1
				shrink_policy:      .disabled
			}
			m_cfg_v := CoreModelCfg{
				threshold: threshold
				vacuous:   true
			}
			mut rep_v := check.run_model[CoreModel, CoreSut, int](cfg_v, core_model_init,
				core_model_gen, core_model_step, core_model_destroy, voidptr(&m_cfg_v))!
			defer {
				rep_v.destroy()
			}
			status = rep_v.status.str()
			int_out = i64(rep_f.shrunk_cmd_len)
			bool_out = rep_f.status == .falsified
				&& rep_f.shrunk_cmd_len < rep_f.original_cmd_len
			bool_sec = !rep_v.passed && rep_v.accepted_steps == 0
			observed_writes = ['state']
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut frame_map := map[string]json2.Any{}
	if 'state' !in observed_writes {
		if state_before != '' || state_after != '' {
			mut st := map[string]json2.Any{}
			st['before'] = json2.Any(state_before)
			st['after'] = json2.Any(state_after)
			frame_map['state'] = json2.Any(st)
		} else {
			frame_map['state'] = json2.Any(0)
		}
	}
	if 'out' !in observed_writes {
		frame_map['out'] = json2.Any(0)
	}
	if frame_map.len > 0 {
		frame_json := json2.Any(frame_map).json_str()
		defer {
			unsafe {
				frame_json.free()
				if state_before != '' {
					state_before.free()
				}
				if state_after != '' {
					state_after.free()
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
			if text_out != '' {
				text_out.free()
			}
		}
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		ctx.record_observation_with_writes(case_id, payload, observed_writes)
	}
}

fn test_check_core_contract() ! {
	cases := [
		'seed-hex-roundtrip-and-split-disjoint',
		'seed-zero-value-fails-closed',
		'seed-unset-algorithm-fails-closed',
		'parse-seed-malformed-rejected',
		'sample-i64-inverted-range-atomic',
		'sample-weighted-index-overflow-rejected-atomic',
		'shrink-i64-min-i64-strict-progress',
		'property-falsified-minimizes-same-failure-code',
		'property-unset-verdict-and-invalid-config-rejected',
		'model-falsified-shrinks-and-vacuous-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'check-core'
		test:     'tools.drift.tests.check_core_drift_test#test_check_core_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_core_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
