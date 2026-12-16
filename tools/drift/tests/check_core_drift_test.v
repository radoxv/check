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

fn drift_ex_seq_pass(_ []u8, ud voidptr) check.Verdict {
	if ud != unsafe { nil } {
		mut cnt := unsafe { &int(ud) }
		unsafe {
			*cnt += 1
		}
	}
	return check.verdict_pass()
}

fn drift_ex_seq_fail_ba(seq []u8, ud voidptr) check.Verdict {
	code := unsafe { *(&int(ud)) }
	for i := 0; i + 1 < seq.len; i++ {
		if seq[i] == u8(`b`) && seq[i + 1] == u8(`a`) {
			return check.verdict_fail(code)
		}
	}
	return check.verdict_pass()
}

fn drift_ex_pair_pass(_ []u8, _ []u8, _ voidptr) check.Verdict {
	return check.verdict_pass()
}

fn drift_ex_pair_fail_diff_first(a []u8, b []u8, _ voidptr) check.Verdict {
	if a.len >= 1 && b.len >= 1 && a[0] != b[0] {
		return check.verdict_fail(732)
	}
	return check.verdict_pass()
}

fn drift_ex_chunk_fail_at_3(_ []u8, cuts []int, _ voidptr) check.Verdict {
	for c in cuts {
		if c == 3 {
			return check.verdict_fail(733)
		}
	}
	return check.verdict_pass()
}

fn drift_ex_chunk_discard_all(_ []u8, _ []int, _ voidptr) check.Verdict {
	return check.verdict_discard()
}

struct DriftDdminSpec {
	tokens []u8
	code   int
}

fn drift_ddmin_pass(_ []u8, _ voidptr) check.Verdict {
	return check.verdict_pass()
}

fn drift_ddmin_unset(_ []u8, _ voidptr) check.Verdict {
	return check.Verdict{}
}

fn drift_ddmin_tokens(cand []u8, ud voidptr) check.Verdict {
	sp := unsafe { &DriftDdminSpec(ud) }
	mut ti := 0
	for b in cand {
		if b == sp.tokens[ti] {
			ti++
			if ti == sp.tokens.len {
				return check.verdict_fail(sp.code)
			}
		}
	}
	return check.verdict_pass()
}

fn drift_ddmin_non_mono(cand []u8, _ voidptr) check.Verdict {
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
		return check.verdict_fail(717)
	}
	return check.verdict_pass()
}

fn drift_ddmin_indices_pair(indices []int, _ voidptr) check.Verdict {
	mut has5 := false
	mut has21 := false
	for idx in indices {
		if idx == 5 {
			has5 = true
		} else if idx == 21 {
			has21 = true
		}
	}
	if has5 && has21 {
		return check.verdict_fail(725)
	}
	return check.verdict_pass()
}

fn drift_verify_one_min_bytes(w []u8, pred check.DdminBytesFn, ud voidptr, code int) bool {
	v0 := pred(w, ud)
	if v0.status != .fail || v0.failure_code != code {
		return false
	}
	if w.len == 0 {
		return true
	}
	mut sub := []u8{len: w.len - 1}
	defer {
		unsafe { sub.free() }
	}
	for skip := 0; skip < w.len; skip++ {
		mut p := 0
		for i := 0; i < w.len; i++ {
			if i != skip {
				sub[p] = w[i]
				p++
			}
		}
		vs := pred(sub, ud)
		if vs.status == .fail && vs.failure_code == code {
			return false
		}
	}
	return true
}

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
	mut writes_transferred := false
	mut state_before := ''
	mut state_after := ''
	mut out_before := ''
	mut out_after := ''
	defer {
		unsafe {
			if err_code != '' {
				err_code.free()
			}
			if text_out != '' {
				text_out.free()
			}
			if state_before != '' {
				state_before.free()
			}
			if state_after != '' {
				state_after.free()
			}
			if out_before != '' {
				out_before.free()
			}
			if out_after != '' {
				out_after.free()
			}
			if witness_ids.cap > 0 {
				witness_ids.free()
			}
			if !writes_transferred && observed_writes.cap > 0 {
				observed_writes.free()
			}
		}
	}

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
		'exhaustive_fail_closed' {
			alpha_len := int(ctx.when_int(case_id, 'int_input')!)
			max_l := int(ctx.when_int(case_id, 'int_arg')!)
			mut zero_ok := false
			if _ := (check.ExhaustiveSeqConfig{}).validate() {
			} else {
				zero_ok = errors.code_of(err) == check.err_invalid_config
				errors.destroy_error(err)
			}
			valid_cfg := check.ExhaustiveSeqConfig{
				min_len:       0
				max_len:       2
				max_cases:     16
				budget_policy: .require_complete
			}
			mut empty_ok := false
			empty_a := []u8{}
			if _ := check.run_exhaustive_seq[u8](valid_cfg, empty_a, drift_ex_seq_pass,
				unsafe { nil }) {
			} else {
				empty_ok = errors.code_of(err) == check.err_empty_domain
				errors.destroy_error(err)
			}
			mut dup_ok := false
			dup_a := [u8(`a`), u8(`b`), u8(`a`)]
			ab_a := [u8(`a`), u8(`b`)]
			mut tiny := []u8{len: 1, init: u8(0xa5)}
			defer {
				unsafe {
					dup_a.free()
					ab_a.free()
					tiny.free()
				}
			}
			if _ := check.run_exhaustive_seq[u8](valid_cfg, dup_a, drift_ex_seq_pass,
				unsafe { nil }) {
			} else {
				dup_ok = errors.code_of(err) == check.err_invalid_input
				errors.destroy_error(err)
			}
			mut calls := 0
			state_before = '${calls}'
			mut cap_ok := false
			if _ := check.run_exhaustive_seq[u8](check.ExhaustiveSeqConfig{
				min_len:       0
				max_len:       3
				max_cases:     14
				budget_policy: .require_complete
			}, ab_a, drift_ex_seq_pass, &calls) {
			} else {
				cap_ok = errors.code_of(err) == check.err_limit_exceeded && calls == 0
				errors.destroy_error(err)
			}
			state_after = '${calls}'
			out_before = '${tiny[0]:02x}'
			mut atomic_ok := false
			if _ := check.decode_exhaustive_seq_into[u8](valid_cfg, ab_a, 3, mut tiny) {
			} else {
				atomic_ok = errors.code_of(err) == check.err_buffer_too_small
					&& tiny[0] == u8(0xa5)
				errors.destroy_error(err)
			}
			out_after = '${tiny[0]:02x}'
			bool_out = zero_ok && empty_ok && dup_ok && cap_ok
			bool_sec = atomic_ok
			if _ := check.count_exhaustive_seqs(alpha_len, 0, max_l) {
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'exhaustive_seq_minimal' {
			alpha_str := ctx.when_str(case_id, 'text_arg')!
			min_l := int(ctx.when_int(case_id, 'int_input')!)
			max_l := int(ctx.when_int(case_id, 'int_arg')!)
			fail_code := int(ctx.when_int(case_id, 'int_limit')!)
			mut alpha := []u8{len: alpha_str.len}
			for i in 0 .. alpha_str.len {
				alpha[i] = alpha_str[i]
			}
			mut dec := []u8{len: max_l}
			defer {
				unsafe {
					alpha.free()
					dec.free()
				}
			}
			cfg := check.ExhaustiveSeqConfig{
				min_len:       min_l
				max_len:       max_l
				max_cases:     512
				budget_policy: .require_complete
			}
			mut rep := check.run_exhaustive_seq[u8](cfg, alpha, drift_ex_seq_fail_ba,
				voidptr(&fail_code))!
			defer {
				rep.destroy()
			}
			mut rep_pass := check.run_exhaustive_seq[u8](cfg, alpha, drift_ex_seq_pass,
				unsafe { nil })!
			defer {
				rep_pass.destroy()
			}
			dec_n := check.decode_exhaustive_seq_into[u8](cfg, alpha, rep.failing_case_index, mut
				dec)!
			mut dec_match := dec_n == rep.counterexample.len
			if dec_match {
				for i in 0 .. dec_n {
					if dec[i] != rep.counterexample[i] {
						dec_match = false
					}
				}
			}
			status = rep.status.str()
			text_out = rep.counterexample.bytestr()
			int_out = i64(rep.total_cases)
			int_sec = i64(rep.failing_case_index)
			bool_out = !rep.passed && rep.has_counterexample && rep.cases_run == 8
				&& rep.failure_code == fail_code && dec_match
			bool_sec = rep_pass.passed && rep_pass.cases_run == rep.total_cases
			observed_writes = ['state', 'out']
		}
		'exhaustive_pairs_minimal' {
			alpha_str := ctx.when_str(case_id, 'text_arg')!
			max_l := int(ctx.when_int(case_id, 'int_input')!)
			bud := u64(ctx.when_int(case_id, 'int_arg')!)
			mut alpha := []u8{len: alpha_str.len}
			for i in 0 .. alpha_str.len {
				alpha[i] = alpha_str[i]
			}
			mut dec_a := []u8{len: max_l}
			mut dec_b := []u8{len: max_l}
			defer {
				unsafe {
					alpha.free()
					dec_a.free()
					dec_b.free()
				}
			}
			cfg := check.ExhaustivePairConfig{
				min_len_a:     0
				max_len_a:     max_l
				min_len_b:     0
				max_len_b:     max_l
				max_cases:     512
				budget_policy: .require_complete
				order:         .by_total_len
			}
			mut rep := check.run_exhaustive_pairs[u8](cfg, alpha, drift_ex_pair_fail_diff_first,
				unsafe { nil })!
			defer {
				rep.destroy()
			}
			lens := check.decode_exhaustive_pair_into[u8](cfg, alpha, rep.failing_case_index, mut
				dec_a, mut dec_b)!
			mut dec_ok := lens.len_a == rep.counterexample_a.len
				&& lens.len_b == rep.counterexample_b.len
			if dec_ok {
				for i in 0 .. lens.len_a {
					if dec_a[i] != rep.counterexample_a[i] {
						dec_ok = false
					}
				}
				for i in 0 .. lens.len_b {
					if dec_b[i] != rep.counterexample_b[i] {
						dec_ok = false
					}
				}
			}
			mut rep_bud := check.run_exhaustive_pairs[u8](check.ExhaustivePairConfig{
				min_len_a:     0
				max_len_a:     max_l
				min_len_b:     0
				max_len_b:     max_l
				max_cases:     bud
				budget_policy: .stop_at_budget
				order:         .by_total_len
			}, alpha, drift_ex_pair_pass, unsafe { nil })!
			defer {
				rep_bud.destroy()
			}
			mut combined := []u8{len: rep.counterexample_a.len + 1 + rep.counterexample_b.len}
			for i in 0 .. rep.counterexample_a.len {
				combined[i] = rep.counterexample_a[i]
			}
			combined[rep.counterexample_a.len] = u8(`|`)
			for i in 0 .. rep.counterexample_b.len {
				combined[rep.counterexample_a.len + 1 + i] = rep.counterexample_b[i]
			}
			text_out = combined.bytestr()
			unsafe { combined.free() }
			status = rep.status.str()
			int_out = i64(rep.total_cases)
			int_sec = i64(rep.failing_case_index)
			bool_out = !rep.passed && rep.has_counterexample && rep.failure_code == 732 && dec_ok
			bool_sec = rep_bud.status == .budget_exhausted && !rep_bud.passed
				&& rep_bud.cases_run == bud
			observed_writes = ['state', 'out']
		}
		'exhaustive_chunk_splits' {
			payload_str := ctx.when_str(case_id, 'text_arg')!
			min_c := int(ctx.when_int(case_id, 'int_input')!)
			max_c := int(ctx.when_int(case_id, 'int_arg')!)
			mut payload := []u8{len: payload_str.len}
			for i in 0 .. payload_str.len {
				payload[i] = payload_str[i]
			}
			mut dec_cuts := []int{len: max_c}
			defer {
				unsafe {
					payload.free()
					dec_cuts.free()
				}
			}
			cfg := check.ExhaustiveChunkSplitConfig{
				min_cuts:      min_c
				max_cuts:      max_c
				max_cases:     64
				budget_policy: .require_complete
				split_policy:  .non_empty_chunks
			}
			mut rep := check.run_exhaustive_chunk_splits[u8](cfg, payload, drift_ex_chunk_fail_at_3,
				unsafe { nil })!
			defer {
				rep.destroy()
			}
			dk := check.decode_exhaustive_chunk_split_into(cfg, payload.len, rep.failing_case_index, mut
				dec_cuts)!
			mut dec_ok := dk == rep.failing_cuts.len
			if dec_ok {
				for i in 0 .. dk {
					if dec_cuts[i] != rep.failing_cuts[i] {
						dec_ok = false
					}
				}
			}
			mut rep_vac := check.run_exhaustive_chunk_splits[u8](cfg, payload,
				drift_ex_chunk_discard_all, unsafe { nil })!
			defer {
				rep_vac.destroy()
			}
			for c in rep.failing_cuts {
				witness_ids << json2.Any(c)
			}
			status = rep.status.str()
			int_out = i64(rep.total_cases)
			int_sec = i64(rep.failing_case_index)
			bool_out = !rep.passed && rep.has_counterexample && rep.failing_cuts.len == 1
				&& rep.failure_code == 733 && dec_ok
			bool_sec = rep_vac.status == .all_discarded && !rep_vac.passed
				&& rep_vac.discards == rep_vac.total_cases
			observed_writes = ['state', 'out']
		}
		'ddmin_fail_closed' {
			mut cfg_ok := false
			if _ := (check.DdminConfig{}).validate() {
			} else {
				cfg_ok = errors.code_of(err) == check.err_invalid_config
				errors.destroy_error(err)
			}
			valid_cfg := check.DdminConfig{
				max_evals:    32
				max_steps:    32
				match_policy: .same_failure_code
				dedup_policy: .disabled
			}
			mut buf := []u8{len: 4, init: u8(`a`)}
			defer {
				unsafe { buf.free() }
			}
			mut base_ok := false
			if mut r := check.ddmin_bytes(buf, valid_cfg, drift_ddmin_pass, unsafe { nil }) {
				r.destroy()
			} else {
				base_ok = errors.code_of(err) == check.err_invalid_input
				errors.destroy_error(err)
			}
			mut neg_ok := false
			if mut r := check.ddmin_indices(-1, valid_cfg, drift_ddmin_indices_pair, unsafe { nil }) {
				r.destroy()
			} else {
				neg_ok = errors.code_of(err) == check.err_invalid_range
				errors.destroy_error(err)
			}
			bool_out = cfg_ok && base_ok
			bool_sec = neg_ok
			if mut r := check.ddmin_bytes(buf, valid_cfg, drift_ddmin_unset, unsafe { nil }) {
				r.destroy()
			} else {
				ok = false
				err_code = '${errors.code_of(err)}'
				category = errors.code_name(errors.category_of(err))
				errors.destroy_error(err)
			}
		}
		'ddmin_bytes_one_minimal' {
			toks_str := ctx.when_str(case_id, 'text_arg')!
			n := int(ctx.when_int(case_id, 'int_input')!)
			fail_code := int(ctx.when_int(case_id, 'int_arg')!)
			mut toks := []u8{len: toks_str.len}
			for i in 0 .. toks_str.len {
				toks[i] = toks_str[i]
			}
			mut inp := []u8{len: n, init: u8(`.`)}
			for i := 0; i < toks.len; i++ {
				pos := ((i + 1) * n) / (toks.len + 1)
				inp[pos] = toks[i]
			}
			mut nm := []u8{len: 7, init: u8(`.`)}
			nm[0] = u8(`C`)
			nm[3] = u8(`A`)
			nm[6] = u8(`C`)
			defer {
				unsafe {
					toks.free()
					inp.free()
					nm.free()
				}
			}
			sp := DriftDdminSpec{
				tokens: toks
				code:   fail_code
			}
			cfg := check.DdminConfig{
				max_evals:         1024
				max_steps:         256
				match_policy:      .same_failure_code
				dedup_policy:      .exact_bounded
				max_cache_entries: 256
				max_cache_bytes:   65536
			}
			mut rep := check.ddmin_bytes(inp, cfg, drift_ddmin_tokens, voidptr(&sp))!
			defer {
				rep.destroy()
			}
			mut r_nm := check.ddmin_bytes(nm, cfg, drift_ddmin_non_mono, unsafe { nil })!
			defer {
				r_nm.destroy()
			}
			status = rep.status.str()
			text_out = rep.witness.bytestr()
			int_out = i64(rep.minimized_len)
			int_sec = i64(rep.failure_code)
			bool_out = rep.is_one_minimal && !rep.budget_exhausted && rep.cache_hits > 0
				&& drift_verify_one_min_bytes(rep.witness, drift_ddmin_tokens, voidptr(&sp),
					fail_code)
			bool_sec = r_nm.is_one_minimal && r_nm.minimized_len == 1
				&& r_nm.witness[0] == u8(`A`)
			observed_writes = ['state', 'out']
		}
		'ddmin_indices_and_budget' {
			count := int(ctx.when_int(case_id, 'int_input')!)
			tight_evals := int(ctx.when_int(case_id, 'int_arg')!)
			mut rep := check.ddmin_indices(count, check.DdminConfig{
				max_evals:         512
				max_steps:         128
				match_policy:      .same_failure_code
				dedup_policy:      .exact_bounded
				max_cache_entries: 128
				max_cache_bytes:   32768
			}, drift_ddmin_indices_pair, unsafe { nil })!
			defer {
				rep.destroy()
			}
			mut rep_bud := check.ddmin_indices(count, check.DdminConfig{
				max_evals:    tight_evals
				max_steps:    64
				match_policy: .same_failure_code
				dedup_policy: .disabled
			}, drift_ddmin_indices_pair, unsafe { nil })!
			defer {
				rep_bud.destroy()
			}
			for w in rep.witness {
				witness_ids << json2.Any(w)
			}
			status = rep_bud.status.str()
			int_out = i64(rep.minimized_len)
			int_sec = i64(rep_bud.evals_run)
			bool_out = rep.status == .minimized_one_minimal && rep.is_one_minimal
				&& !rep.budget_exhausted && rep.failure_code == 725
			bool_sec = rep_bud.budget_exhausted && !rep_bud.is_one_minimal
				&& rep_bud.evals_run == tight_evals
			observed_writes = ['state', 'out']
		}
		else {
			return error('unsupported operation: ${op}')
		}
	}

	mut frame_map := map[string]json2.Any{}
	mut st_frame := map[string]json2.Any{}
	mut out_frame := map[string]json2.Any{}
	defer {
		unsafe {
			frame_map.free()
			st_frame.free()
			out_frame.free()
		}
	}
	if 'state' !in observed_writes {
		if state_before != '' || state_after != '' {
			st_frame['before'] = json2.Any(state_before)
			st_frame['after'] = json2.Any(state_after)
			frame_map['state'] = json2.Any(st_frame)
		} else {
			frame_map['state'] = json2.Any(0)
		}
	}
	if 'out' !in observed_writes {
		if out_before != '' || out_after != '' {
			out_frame['before'] = json2.Any(out_before)
			out_frame['after'] = json2.Any(out_after)
			frame_map['out'] = json2.Any(out_frame)
		} else {
			frame_map['out'] = json2.Any(0)
		}
	}
	if frame_map.len > 0 {
		frame_json := json2.Any(frame_map).json_str()
		defer {
			unsafe { frame_json.free() }
		}
		ctx.check_frame(case_id, frame_json)!
	}

	mut obs_map := map[string]json2.Any{}
	defer {
		unsafe { obs_map.free() }
	}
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
		unsafe { obs.free() }
	}
	ctx.check_projection(case_id, obs)!
	if !ctx.in_mutation {
		payload := json2.decode[json2.Any](obs)!
		writes_transferred = true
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
		'exhaustive-config-duplicates-and-overflow-rejected',
		'exhaustive-seq-minimal-counterexample-and-decode',
		'exhaustive-pairs-total-len-minimal-and-budget',
		'exhaustive-chunk-splits-minimal-cuts-and-all-discarded',
		'ddmin-config-baseline-and-unset-verdict-rejected',
		'ddmin-bytes-one-minimal-exact-cache-and-non-monotonic',
		'ddmin-indices-one-minimal-and-budget-exhausted',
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
