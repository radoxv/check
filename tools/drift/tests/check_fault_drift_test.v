module main

import base.clock
import base.errors
import check
import check.fault
import drift_v
import time
import x.json2

fn run_fault_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'injector_zero_check' {
			pt := ctx.when_str(case_id, 'text_arg')!
			mut fi := fault.FaultInjector{}
			if _, _ := fi.check(pt) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'point_invalid_and_foreign' {
			bad_name := ctx.when_str(case_id, 'text_arg')!
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(1, .pcg32_v1)!
			cfg := fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            8
				unknown_point_policy: .pass_through
				clock:                clk
			}
			mut fi1 := fault.seeded(cfg)!
			defer {
				fi1.destroy()
			}
			mut fi2 := fault.seeded(cfg)!
			defer {
				fi2.destroy()
			}
			pid1 := fi1.register_point('io.read')!
			mut rep_before := fi2.report()!
			mut foreign_rejected := false
			if _, _ := fi2.check_id(pid1) {
			} else {
				foreign_rejected = errors.code_of(err) == fault.err_invalid_point
				errors.destroy_error(err)
			}
			rep_after := fi2.report()!
			state_before = '${rep_before.total_checks}:${rep_before.unknown_hits}'
			state_after = '${rep_after.total_checks}:${rep_after.unknown_hits}'
			if _ := fault.new_point_name(bad_name) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = foreign_rejected
		}
		'fail_next_once' {
			pt := ctx.when_str(case_id, 'text_arg')!
			fcode := int(ctx.when_int(case_id, 'int_input')!)
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(9, .pcg32_v1)!
			mut fi := fault.seeded(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            8
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				fi.destroy()
			}
			fi.fail_next(pt, fault.fail_error(fcode, .unavailable)!)!
			f1, inj1 := fi.check(pt)!
			_, inj2 := fi.check(pt)!
			rep := fi.report()!
			int_out = i64(rep.total_injected)
			int_sec = i64(rep.total_checks)
			bool_out = inj1 && !inj2 && f1.error_code == fcode
			observed_writes = ['state']
		}
		'fail_after_exact' {
			skip_hits := u64(ctx.when_int(case_id, 'int_input')!)
			trig_cnt := u64(ctx.when_int(case_id, 'int_arg')!)
			total_hits := int(ctx.when_int(case_id, 'int_limit')!)
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(13, .pcg32_v1)!
			mut fi := fault.seeded(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            16
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				fi.destroy()
			}
			fi.fail_after('op.step', skip_hits, trig_cnt, fault.fail_error(50002, .unavailable)!)!
			mut buf := []u8{cap: total_hits * 2}
			defer {
				unsafe { buf.free() }
			}
			for i := 0; i < total_hits; i++ {
				if i > 0 {
					buf << `,`
				}
				_, inj := fi.check('op.step')!
				buf << if inj { `1` } else { `0` }
			}
			text_out = buf.bytestr()
			rep_after := fi.report()!
			bool_out = rep_after.total_injected == trig_cnt
			observed_writes = ['state']
		}
		'fail_probabilistic_replay' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			prob := u16(ctx.when_int(case_id, 'int_arg')!)
			n := int(ctx.when_int(case_id, 'int_limit')!)
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			mut plan := fault.new_plan(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            64
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				plan.destroy()
			}
			plan.fail_probabilistic('net.send', prob, fault.cap_unlimited(), fault.fail_error(50003,
				.unavailable)!)!
			mut fi1 := fault.new_injector(&plan)!
			defer {
				fi1.destroy()
			}
			mut fi2 := fault.new_injector(&plan)!
			defer {
				fi2.destroy()
			}
			mut seq1 := []bool{cap: n}
			defer {
				unsafe { seq1.free() }
			}
			mut all_match := true
			for _ in 0 .. n {
				_, inj1 := fi1.check('net.send')!
				_, inj2 := fi2.check('net.send')!
				seq1 << inj1
				if inj1 != inj2 {
					all_match = false
				}
			}
			rep_prob := fi1.report()!
			inj_count := rep_prob.total_injected
			fi1.reset()!
			mut reset_match := true
			for i in 0 .. n {
				_, inj_r := fi1.check('net.send')!
				if inj_r != seq1[i] {
					reset_match = false
				}
			}
			bool_out = all_match && reset_match
			bool_sec = inj_count > 0 && inj_count < u64(n)
			observed_writes = ['state']
		}
		'unknown_point_reject' {
			pt := ctx.when_str(case_id, 'text_arg')!
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(21, .pcg32_v1)!
			mut fi := fault.seeded(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            8
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				fi.destroy()
			}
			before := fi.report()!
			if _, _ := fi.check(pt) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			after := fi.report()!
			bool_out = before.total_checks == after.total_checks
				&& before.unknown_hits == after.unknown_hits
			state_before = '${before.total_checks}:${before.unknown_hits}'
			state_after = '${after.total_checks}:${after.unknown_hits}'
		}
		'unknown_point_pass_through' {
			pt := ctx.when_str(case_id, 'text_arg')!
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(22, .pcg32_v1)!
			mut fi := fault.seeded(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            8
				unknown_point_policy: .pass_through
				clock:                clk
			})!
			defer {
				fi.destroy()
			}
			_, inj := fi.check(pt)!
			rep := fi.report()!
			int_out = i64(rep.unknown_hits)
			int_sec = i64(rep.total_checks)
			bool_out = inj
			observed_writes = ['state']
		}
		'manual_clock_delay_trace' {
			init_ns := u64(ctx.when_int(case_id, 'int_input')!)
			delay_ns := u64(ctx.when_int(case_id, 'int_arg')!)
			mut mclk := clock.new_manual_clock(clock.now_utc(), init_ns)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(31, .pcg32_v1)!
			mut fi := fault.seeded(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            4
				max_trace:            8
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				fi.destroy()
			}
			fi.fail_next('disk.flush', fault.fail_delay(delay_ns)!)!
			f, inj := fi.check('disk.flush')!
			if inj && f.kind == .delay_ns {
				mclk.advance(time.Duration(i64(f.delay_ns)))!
			}
			_, _ = fi.check('disk.flush')!
			mut tr := []fault.TraceEntry{len: 8}
			defer {
				unsafe { tr.free() }
			}
			n := fi.copy_trace_into(mut tr)!
			int_out = i64(f.delay_ns)
			int_sec = i64(mclk.monotonic_now_ns())
			bool_out = inj && n == 2 && tr[0].timestamp_ns == init_ns
				&& tr[1].timestamp_ns == init_ns + delay_ns
			observed_writes = ['state', 'out']
		}
		'failure_raise_non_err' {
			partial := int(ctx.when_int(case_id, 'int_input')!)
			f := fault.fail_partial_io(partial)!
			if _ := f.raise() {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'rule_limit_atomic' {
			max_rules := int(ctx.when_int(case_id, 'int_input')!)
			extra_pt := ctx.when_str(case_id, 'text_arg')!
			mut mclk := clock.new_manual_clock(clock.now_utc(), 0)!
			defer {
				mclk.destroy()
			}
			clk := mclk.monotonic_source()!
			s := check.seed_from_u64(41, .pcg32_v1)!
			mut plan := fault.new_plan(fault.PlanConfig{
				seed:                 s
				max_points:           4
				max_rules:            max_rules
				max_trace:            8
				unknown_point_policy: .reject_unknown
				clock:                clk
			})!
			defer {
				plan.destroy()
			}
			f := fault.fail_error(50010, .unavailable)!
			for i := 0; i < max_rules; i++ {
				plan.fail_next('io.read.${i}', f)!
			}
			mut fi_before := fault.new_injector(&plan)!
			rep_before := fi_before.report()!
			fi_before.destroy()
			if _ := plan.fail_next(extra_pt, f) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			mut fi := fault.new_injector(&plan)!
			defer {
				fi.destroy()
			}
			rep := fi.report()!
			bool_out = rep.rule_count == rep_before.rule_count
				&& rep.point_count == rep_before.point_count
			state_before = '${rep_before.rule_count}:${rep_before.point_count}'
			state_after = '${rep.rule_count}:${rep.point_count}'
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

fn test_check_fault_contract() ! {
	cases := [
		'injector-zero-value-fails-closed',
		'point-name-invalid-and-foreign-id-rejected',
		'fail-next-triggers-once-then-passes',
		'fail-after-schedule-exact-pattern',
		'fail-probabilistic-deterministic-replay',
		'unknown-point-reject-atomic',
		'unknown-point-pass-through-records-hit',
		'manual-clock-delay-and-trace-timestamps',
		'failure-raise-non-error-kind-fails-closed',
		'rule-limit-exceeded-atomic',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'check-fault'
		test:     'tools.drift.tests.check_fault_drift_test#test_check_fault_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_fault_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
