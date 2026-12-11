module main

import base.errors
import check
import check.fuzz
import drift_v
import x.json2

fn fuzz_dummy_target(input []u8, _ voidptr) fuzz.TargetOutcome {
	_ = input
	return fuzz.TargetOutcome{
		status:        .ok
		coverage_hash: 1
	}
}

fn fuzz_needle_target(input []u8, user_data voidptr) fuzz.TargetOutcome {
	needle := unsafe { &string(user_data) }
	nlen := needle.len
	mut best_prefix := 0
	if nlen > 0 && input.len > 0 {
		for i := 0; i < input.len; i++ {
			mut k := 0
			for k < nlen && i + k < input.len && input[i + k] == (*needle)[k] {
				k++
			}
			if k == nlen {
				return fuzz.TargetOutcome{
					status:        .crash
					coverage_hash: 0xdead
					error_code:    9001
				}
			}
			if k > best_prefix {
				best_prefix = k
			}
		}
	}
	if best_prefix > 0 {
		return fuzz.TargetOutcome{
			status:        .interesting
			coverage_hash: 0x1000 + u64(best_prefix)
		}
	}
	return fuzz.TargetOutcome{
		status:        .ok
		coverage_hash: u64(input.len + 1)
	}
}

fn fuzz_bytes_eq(a []u8, b []u8) bool {
	if a.len != b.len {
		return false
	}
	for i := 0; i < a.len; i++ {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

fn run_fuzz_case(mut ctx drift_v.DriftContext, case_id string) ! {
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
		'corpus_zero_add' {
			text := ctx.when_str(case_id, 'text_arg')!
			mut c := fuzz.Corpus{}
			s := check.seed_from_u64(1, .pcg32_v1)!
			if _ := c.add(text.bytes(), 1, s) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'corpus_dedup_budget' {
			max_entries := int(ctx.when_int(case_id, 'int_input')!)
			max_bytes := int(ctx.when_int(case_id, 'int_arg')!)
			t1 := ctx.when_str(case_id, 'text_arg')!
			t2 := ctx.when_str(case_id, 'text_secondary')!
			s := check.seed_from_u64(7, .pcg32_v1)!
			mut c := fuzz.new_corpus(fuzz.CorpusConfig{
				target_id:       1
				target_version:  1
				max_entries:     max_entries
				max_input_bytes: max_bytes
				max_total_bytes: max_bytes
				dedup_policy:    .by_content
			})!
			defer {
				c.destroy()
			}
			a1 := c.add(t1.bytes(), 10, s)!
			dup := c.add(t1.bytes(), 20, s)!
			a2 := c.add(t2.bytes(), 30, s)!
			over_budget := '0123456789a'
			mut budget_rejected := false
			if _ := c.add(over_budget.bytes(), 40, s) {
			} else {
				budget_rejected = errors.code_of(err) == fuzz.err_limit_exceeded
				errors.destroy_error(err)
			}
			int_out = i64(c.len())
			int_sec = i64(c.total_bytes())
			bool_out = a1 && !dup && a2 && budget_rejected && c.len() == 2 && c.total_bytes() == 6
			observed_writes = ['state']
		}
		'corpus_full_atomic' {
			cap_entries := int(ctx.when_int(case_id, 'int_input')!)
			new_item := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(5, .pcg32_v1)!
			mut c := fuzz.new_corpus(fuzz.CorpusConfig{
				target_id:       1
				target_version:  1
				max_entries:     cap_entries
				max_input_bytes: 32
				max_total_bytes: 64
				dedup_policy:    .by_content
			})!
			defer {
				c.destroy()
			}
			for i := 0; i < cap_entries; i++ {
				item := 'item-${i}'
				_ = c.add(item.bytes(), u64(i + 1), s)!
			}
			len_before := c.len()
			bytes_before := c.total_bytes()
			if _ := c.add(new_item.bytes(), 99, s) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			bool_out = c.len() == len_before && c.total_bytes() == bytes_before
			state_before = '${len_before}:${bytes_before}'
			state_after = '${c.len()}:${c.total_bytes()}'
		}
		'case_roundtrip' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			crash_code := int(ctx.when_int(case_id, 'int_arg')!)
			payload := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(seed_val, .xoshiro256ss_v1)!
			mut orig := fuzz.new_case(payload.bytes(), 64, s, 100, 1, 0x1234, crash_code)!
			defer {
				orig.destroy()
			}
			sz := orig.encoded_size()!
			mut buf := []u8{len: sz}
			defer {
				unsafe { buf.free() }
			}
			written := orig.encode_into(mut buf)!
			mut dec := fuzz.decode_case(buf[..written], 64)!
			defer {
				dec.destroy()
			}
			text_out = dec.bytes().bytestr()
			int_out = i64(dec.crash_error_code())
			bool_out = dec.is_valid() && dec.target_id() == 100 && dec.target_version() == 1
				&& dec.coverage_hash() == 0x1234
			observed_writes = ['out']
		}
		'case_corrupt_crc' {
			payload := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(11, .pcg32_v1)!
			mut orig := fuzz.new_case(payload.bytes(), 64, s, 1, 1, 1, 0)!
			defer {
				orig.destroy()
			}
			sz := orig.encoded_size()!
			mut buf := []u8{len: sz}
			defer {
				unsafe { buf.free() }
			}
			written := orig.encode_into(mut buf)!
			buf[written - 1] ^= 0x01
			mut crc_rejected := false
			if _ := fuzz.decode_case(buf[..written], 64) {
			} else {
				crc_rejected = errors.code_of(err) == fuzz.err_corrupt_case
				errors.destroy_error(err)
			}
			buf[written - 1] ^= 0x01
			buf[20] = 0xff
			buf[21] = 0xff
			buf[22] = 0xff
			buf[23] = 0xff
			if _ := fuzz.decode_case(buf[..written], 64) {
			} else {
				if crc_rejected {
					ok = false
					err_code = '${errors.code_of(err)}'
					category = errors.code_name(errors.category_of(err))
				}
				errors.destroy_error(err)
			}
		}
		'case_version_mismatch' {
			case_ver := u32(ctx.when_int(case_id, 'int_input')!)
			target_ver := u32(ctx.when_int(case_id, 'int_arg')!)
			s := check.seed_from_u64(3, .pcg32_v1)!
			mut c := fuzz.new_case('abc'.bytes(), 64, s, 10, case_ver, 1, 0)!
			defer {
				c.destroy()
			}
			t := fuzz.new_target(fuzz.TargetConfig{
				target_id:       10
				target_version:  target_ver
				max_input_bytes: 64
				func:            fuzz_dummy_target
			})!
			if _ := c.replay(t) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'mutator_det_bounded' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			max_bytes := int(ctx.when_int(case_id, 'int_arg')!)
			seed_in := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			mut m1 := fuzz.new_mutator(fuzz.MutatorConfig{
				seed:                   s
				max_input_bytes:        max_bytes
				max_mutations_per_step: 4
			})!
			mut m2 := fuzz.new_mutator(fuzz.MutatorConfig{
				seed:                   s
				max_input_bytes:        max_bytes
				max_mutations_per_step: 4
			})!
			mut dst1 := []u8{len: max_bytes}
			mut dst2 := []u8{len: max_bytes}
			defer {
				unsafe {
					dst1.free()
					dst2.free()
				}
			}
			r1 := m1.next_into(seed_in.bytes(), []u8{}, mut dst1)!
			r2 := m2.next_into(seed_in.bytes(), []u8{}, mut dst2)!
			bool_out = r1.out_len <= max_bytes && r1.out_len == r2.out_len
				&& fuzz_bytes_eq(dst1[..r1.out_len], dst2[..r2.out_len])
			bool_sec = r1.mutations_applied >= 1 && r1.mutations_applied <= 4
				&& r1.last_op != .unset
			observed_writes = ['state', 'out']
		}
		'fuzz_empty_corpus' {
			s := check.seed_from_u64(1, .pcg32_v1)!
			t := fuzz.new_target(fuzz.TargetConfig{
				target_id:       1
				target_version:  1
				max_input_bytes: 32
				func:            fuzz_dummy_target
			})!
			mut c := fuzz.new_corpus(fuzz.CorpusConfig{
				target_id:       1
				target_version:  1
				max_entries:     4
				max_input_bytes: 32
				max_total_bytes: 64
				dedup_policy:    .by_content
			})!
			defer {
				c.destroy()
			}
			len_before := c.len()
			bytes_before := c.total_bytes()
			if _ := fuzz.run(t, mut c, fuzz.RunConfig{
				seed:                   s
				max_iterations:         10
				max_mutations_per_step: 2
				minimize_policy:        .disabled
				crash_stop_policy:      .stop_on_first
			}) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			state_before = '${len_before}:${bytes_before}'
			state_after = '${c.len()}:${c.total_bytes()}'
		}
		'fuzz_find_minimize_exact' {
			seed_val := u64(ctx.when_int(case_id, 'int_input')!)
			max_iters := int(ctx.when_int(case_id, 'int_arg')!)
			needle := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(seed_val, .pcg32_v1)!
			t := fuzz.new_target(fuzz.TargetConfig{
				target_id:       50
				target_version:  1
				max_input_bytes: 32
				func:            fuzz_needle_target
				user_data:       voidptr(&needle)
			})!
			mut c := fuzz.new_corpus(fuzz.CorpusConfig{
				target_id:       50
				target_version:  1
				max_entries:     16
				max_input_bytes: 32
				max_total_bytes: 512
				dedup_policy:    .by_content
			})!
			defer {
				c.destroy()
			}
			initial := 'AAABUF!ZZ'
			_ = c.add(initial.bytes(), 1, s)!
			mut rep := fuzz.run(t, mut c, fuzz.RunConfig{
				seed:                   s
				max_iterations:         max_iters
				max_mutations_per_step: 2
				minimize_policy:        .enabled
				minimize:               fuzz.MinimizeConfig{
					max_steps:    64
					max_attempts: 256
					crash_match:  .exact_error_code
				}
				crash_stop_policy:      .stop_on_first
			})!
			defer {
				rep.destroy()
			}
			text_out = rep.crash_case.bytes().bytestr()
			int_out = i64(rep.crash_error_code)
			bool_out = rep.has_crash && rep.minimized_crash_len < rep.original_crash_len
			observed_writes = ['state']
		}
		'minimize_non_crash' {
			safe_text := ctx.when_str(case_id, 'text_arg')!
			s := check.seed_from_u64(7, .pcg32_v1)!
			mut c := fuzz.new_case(safe_text.bytes(), 32, s, 1, 1, 1, 9001)!
			defer {
				c.destroy()
			}
			t := fuzz.new_target(fuzz.TargetConfig{
				target_id:       1
				target_version:  1
				max_input_bytes: 32
				func:            fuzz_dummy_target
			})!
			len_before := c.bytes().len
			valid_before := c.is_valid()
			code_before := c.crash_error_code()
			if mut min_c, _ := c.minimize(t, fuzz.MinimizeConfig{
				max_steps:    16
				max_attempts: 64
				crash_match:  .exact_error_code
			}) {
				min_c.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
			state_before = '${len_before}:${valid_before}:${code_before}'
			state_after = '${c.bytes().len}:${c.is_valid()}:${c.crash_error_code()}'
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

fn test_check_fuzz_contract() ! {
	cases := [
		'corpus-zero-value-fails-closed',
		'corpus-dedup-and-byte-budget-enforced',
		'corpus-full-rejection-atomic',
		'case-encode-decode-roundtrip-valid',
		'case-corrupted-crc-and-length-rejected',
		'case-replay-version-mismatch-rejected',
		'mutator-bounded-and-deterministic',
		'fuzz-run-empty-corpus-fails-closed',
		'fuzz-run-finds-and-minimizes-exact-crash-code',
		'case-minimize-non-reproducible-rejected',
	]
	outcome := drift_v.run_drift_case(drift_v.RunOptions{
		contract: 'check-fuzz'
		test:     'tools.drift.tests.check_fuzz_drift_test#test_check_fuzz_contract'
		cases:    cases
	}, fn (mut ctx drift_v.DriftContext) ! {
		for cid in ctx.cases {
			run_fuzz_case(mut ctx, cid)!
		}
	})!
	assert outcome == 'passed'
}
