module fuzz

import base.errors
import check

fn make_seed() check.Seed {
	return check.seed_from_u64(42, .xoshiro256ss_v1) or { panic('seed_from_u64 failed') }
}

fn make_pcg_seed() check.Seed {
	return check.seed_from_u64(77, .pcg32_v1) or { panic('seed_from_u64 failed') }
}

fn bytes_from_str(s string) []u8 {
	if s == '' {
		return []u8{}
	}
	mut out := []u8{len: s.len}
	for i := 0; i < s.len; i++ {
		out[i] = s[i]
	}
	return out
}

fn free_buf(mut b []u8) {
	if b.cap > 0 {
		unsafe {
			b.free()
		}
	}
	b = []u8{}
}

fn target_unset(input []u8, _ voidptr) TargetOutcome {
	_ = input
	return TargetOutcome{
		status: .unset
	}
}

fn target_ok(input []u8, _ voidptr) TargetOutcome {
	return TargetOutcome{
		status:        .ok
		coverage_hash: u64(input.len) + 1
	}
}

fn target_bug_exact(input []u8, _ voidptr) TargetOutcome {
	if input.len >= 4 {
		for i := 0; i <= input.len - 4; i++ {
			if input[i] == `B` && input[i + 1] == `U` && input[i + 2] == `G`
				&& input[i + 3] == `!` {
				return TargetOutcome{
					status:        .crash
					coverage_hash: 0xdeadbeef
					error_code:    9001
				}
			}
		}
	}
	if input.len > 0 && input[0] == 0x5a {
		return TargetOutcome{
			status:        .interesting
			coverage_hash: u64(0x100 + input.len)
		}
	}
	return TargetOutcome{
		status:        .ok
		coverage_hash: u64(input.len + 1)
	}
}

// Target where long input (>= 6) with "AA" crashes with code 100,
// while shorter input (< 6) with "AA" crashes with code 200.
fn target_two_codes(input []u8, _ voidptr) TargetOutcome {
	mut has_aa := false
	for i := 0; i + 1 < input.len; i++ {
		if input[i] == `A` && input[i + 1] == `A` {
			has_aa = true
			break
		}
	}
	if !has_aa {
		return TargetOutcome{
			status: .ok
		}
	}
	if input.len >= 6 {
		return TargetOutcome{
			status:     .crash
			error_code: 100
		}
	}
	return TargetOutcome{
		status:     .crash
		error_code: 200
	}
}

fn target_multi_crash(input []u8, _ voidptr) TargetOutcome {
	if input.len > 0 {
		return TargetOutcome{
			status:        .crash
			coverage_hash: u64(input.len)
			error_code:    700 + int(input[0])
		}
	}
	return TargetOutcome{
		status: .ok
	}
}

fn target_unset_on_short(input []u8, _ voidptr) TargetOutcome {
	if input.len >= 2 {
		return TargetOutcome{
			status:     .crash
			error_code: 55
		}
	}
	return TargetOutcome{
		status: .unset
	}
}

fn test_zero_values_fail_closed() {
	s := make_seed()
	mut z_corpus := Corpus{}
	assert !z_corpus.is_valid()
	assert z_corpus.len() == 0
	assert z_corpus.cap() == 0
	assert z_corpus.total_bytes() == 0
	assert z_corpus.unique_coverage_count() == 0

	mut abc := bytes_from_str('abc')
	defer {
		free_buf(mut abc)
	}
	if _ := z_corpus.add(abc, 1, s) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z_corpus.at(0) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z_corpus.case_at(0) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	z_corpus.destroy()

	mut z_case := Case{}
	assert !z_case.is_valid()
	assert z_case.len() == 0
	assert z_case.bytes().len == 0
	assert z_case.target_id() == 0
	assert z_case.target_version() == 0
	assert !z_case.seed().is_valid()

	z_target := Target{}
	assert !z_target.is_valid()

	if _ := z_case.replay(z_target) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	if _ := z_case.encoded_size() {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	mut buf := []u8{len: 64}
	defer {
		unsafe {
			buf.free()
		}
	}
	if _ := z_case.encode_into(mut buf) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
	z_case.destroy()

	mut z_mut := Mutator{}
	assert !z_mut.is_valid()
	if _ := z_mut.next_into(abc, abc, mut buf) {
		assert false
	} else {
		assert err.code() == err_uninitialized
		errors.destroy_error(err)
	}
}

fn test_corpus_dedup_budget_and_full_atomic() {
	s := make_seed()
	mut corpus := new_corpus(CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     2
		max_input_bytes: 8
		max_total_bytes: 10
		dedup_policy:    .by_content
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut abc := bytes_from_str('abc')
	mut xyz := bytes_from_str('xyz')
	mut new_item := bytes_from_str('new')
	mut too_long := bytes_from_str('123456789')
	defer {
		free_buf(mut abc)
		free_buf(mut xyz)
		free_buf(mut new_item)
		free_buf(mut too_long)
	}

	if added1 := corpus.add(abc, 11, s) {
		assert added1
	} else {
		errors.destroy_error(err)
		assert false
	}
	// Duplicate under .by_content even with different coverage_hash returns false.
	if dup1 := corpus.add(abc, 22, s) {
		assert !dup1
	} else {
		errors.destroy_error(err)
		assert false
	}

	if added2 := corpus.add(xyz, 33, s) {
		assert added2
	} else {
		errors.destroy_error(err)
		assert false
	}
	assert corpus.len() == 2
	assert corpus.total_bytes() == 6
	assert corpus.unique_coverage_count() == 2

	// Adding duplicate when corpus is full returns (false, no error) atomically.
	if dup_full := corpus.add(xyz, 33, s) {
		assert !dup_full
	} else {
		errors.destroy_error(err)
		assert false
	}
	assert corpus.len() == 2
	assert corpus.total_bytes() == 6

	// Adding novel entry when corpus is full fails with err_corpus_full atomically.
	if _ := corpus.add(new_item, 44, s) {
		assert false
	} else {
		assert err.code() == err_corpus_full
		errors.destroy_error(err)
	}
	assert corpus.len() == 2
	assert corpus.total_bytes() == 6

	// Oversized input rejected with err_input_too_large.
	if _ := corpus.add(too_long, 55, s) {
		assert false
	} else {
		assert err.code() == err_input_too_large
		errors.destroy_error(err)
	}

	// Out-of-bounds access rejected with err_index_out_of_bounds.
	if _ := corpus.at(2) {
		assert false
	} else {
		assert err.code() == err_index_out_of_bounds
		errors.destroy_error(err)
	}

	// Budget limit check (max_entries = 4, max_total_bytes = 8).
	mut c2 := new_corpus(CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     4
		max_input_bytes: 6
		max_total_bytes: 8
		dedup_policy:    .by_coverage_and_content
	}) or {
		errors.destroy_error(err)
		corpus.destroy()
		assert false
		return
	}
	mut five := bytes_from_str('12345')
	mut four := bytes_from_str('6789')
	defer {
		free_buf(mut five)
		free_buf(mut four)
	}
	if added_c2 := c2.add(five, 10, s) {
		assert added_c2
	} else {
		errors.destroy_error(err)
		assert false
	}
	// Under .by_coverage_and_content, same bytes with DIFFERENT coverage_hash is novel,
	// so it checks byte budget (5 + 5 = 10 > 8) -> err_limit_exceeded.
	if _ := c2.add(five, 20, s) {
		assert false
	} else {
		assert err.code() == err_limit_exceeded
		errors.destroy_error(err)
	}
	if _ := c2.add(four, 30, s) {
		assert false
	} else {
		assert err.code() == err_limit_exceeded
		errors.destroy_error(err)
	}
	assert c2.len() == 1
	assert c2.total_bytes() == 5
	c2.destroy()
	corpus.destroy()
}

fn test_case_frame_roundtrip_and_corruption() {
	s := make_pcg_seed()
	mut payload := bytes_from_str('hello-fuzz')
	defer {
		free_buf(mut payload)
	}
	mut c := new_case(payload, 64, s, 99, 3, 0x12345678, 707) or {
		panic('new_case failed')
	}

	need := c.encoded_size() or { panic('encoded_size failed') }
	assert need == 52 + payload.len + 4

	mut small := []u8{len: 16}
	defer {
		unsafe {
			small.free()
		}
	}
	if _ := c.encode_into(mut small) {
		assert false
	} else {
		assert err.code() == err_buffer_too_small
		errors.destroy_error(err)
	}

	mut frame := []u8{len: need}
	defer {
		unsafe {
			frame.free()
		}
	}
	written := c.encode_into(mut frame) or { panic('encode_into failed') }
	assert written == need

	mut decoded := decode_case(frame, 64) or { panic('decode_case failed') }
	assert decoded.is_valid()
	assert decoded.len() == payload.len
	assert bytes_equal(decoded.bytes(), payload)
	assert decoded.target_id() == 99
	assert decoded.target_version() == 3
	assert decoded.coverage_hash() == 0x12345678
	assert decoded.crash_error_code() == 707
	assert decoded.seed().lo() == s.lo()
	assert decoded.seed().algorithm() == .pcg32_v1

	// Exceeding max_input_bytes on decode -> err_input_too_large.
	if _ := decode_case(frame, payload.len - 1) {
		assert false
	} else {
		assert err.code() == err_input_too_large
		errors.destroy_error(err)
	}

	// Bit flip in payload -> err_corrupt_case.
	frame[52] ^= 0x01
	if _ := decode_case(frame, 64) {
		assert false
	} else {
		assert err.code() == err_corrupt_case
		errors.destroy_error(err)
	}
	frame[52] ^= 0x01

	// Bit flip in CRC -> err_corrupt_case.
	frame[need - 1] ^= 0x80
	if _ := decode_case(frame, 64) {
		assert false
	} else {
		assert err.code() == err_corrupt_case
		errors.destroy_error(err)
	}
	frame[need - 1] ^= 0x80

	// Truncated frame -> err_corrupt_case.
	if _ := decode_case(frame[..need - 1], 64) {
		assert false
	} else {
		assert err.code() == err_corrupt_case
		errors.destroy_error(err)
	}

	// Trailing garbage byte -> err_corrupt_case.
	mut with_trailing := []u8{len: need + 1}
	defer {
		unsafe {
			with_trailing.free()
		}
	}
	copy_slice_into(mut with_trailing, 0, frame)
	with_trailing[need] = 0xaa
	if _ := decode_case(with_trailing, 64) {
		assert false
	} else {
		assert err.code() == err_corrupt_case
		errors.destroy_error(err)
	}

	// 0xffffffff payload_len attack -> err_corrupt_case (not OOM or integer overflow).
	mut attack := []u8{len: need}
	defer {
		unsafe {
			attack.free()
		}
	}
	copy_slice_into(mut attack, 0, frame)
	write_le_u32(mut attack, 20, u32(0xffffffff))
	if _ := decode_case(attack, 64) {
		assert false
	} else {
		assert err.code() == err_corrupt_case
		errors.destroy_error(err)
	}
	decoded.destroy()
	c.destroy()
}

fn test_replay_version_mismatch_and_unset_status() {
	s := make_seed()
	mut payload := bytes_from_str('1234')
	defer {
		free_buf(mut payload)
	}
	mut c := new_case(payload, 32, s, 10, 1, 0, 0) or { panic('new_case failed') }

	t_v2 := new_target(TargetConfig{
		target_id:       10
		target_version:  2
		max_input_bytes: 32
		func:            target_ok
	}) or { panic('new_target failed') }

	if _ := c.replay(t_v2) {
		assert false
	} else {
		assert err.code() == err_target_version_mismatch
		errors.destroy_error(err)
	}

	t_unset := new_target(TargetConfig{
		target_id:       10
		target_version:  1
		max_input_bytes: 32
		func:            target_unset
	}) or { panic('new_target unset failed') }

	if _ := c.replay(t_unset) {
		assert false
	} else {
		assert err.code() == err_invalid_input
		errors.destroy_error(err)
	}
	c.destroy()
}

fn test_minimize_policies_and_double_destroy_safety() {
	s := make_seed()
	t := new_target(TargetConfig{
		target_id:       7
		target_version:  1
		max_input_bytes: 64
		func:            target_two_codes
	}) or { panic('new_target failed') }

	// Safe input fails baseline check -> err_replay_non_reproducible.
	mut safe := bytes_from_str('safe')
	mut padded := bytes_from_str('xyAAzw12')
	mut already_min := []u8{len: 6}
	already_min[4] = `A`
	already_min[5] = `A`
	mut two_bytes := bytes_from_str('12')
	defer {
		free_buf(mut safe)
		free_buf(mut padded)
		free_buf(mut already_min)
		free_buf(mut two_bytes)
	}
	mut safe_case := new_case(safe, 64, s, 7, 1, 0, 100) or { panic('new_case safe') }
	if _, _ := safe_case.minimize(t, MinimizeConfig{
		max_steps:    16
		max_attempts: 64
		crash_match:  .exact_error_code
	})
	{
		assert false
	} else {
		assert err.code() == err_replay_non_reproducible
		errors.destroy_error(err)
	}
	safe_case.destroy()

	// Padded input of len 8 with "AA" triggers error_code 100.
	mut c_exact := new_case(padded, 64, s, 7, 1, 0, 100) or { panic('new_case padded') }

	// .exact_error_code preserves code 100 (cannot shrink below len 6!).
	mut min_exact, stats_exact := c_exact.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .exact_error_code
	}) or { panic('minimize exact failed') }
	assert stats_exact.minimized_len == 6
	rep_exact := min_exact.replay(t) or { panic('replay min_exact failed') }
	assert rep_exact.status == .crash
	assert rep_exact.error_code == 100
	min_exact.destroy()

	// .any_crash allows shrinking to "AA" (len 2, code 200).
	mut min_any, stats_any := c_exact.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .any_crash
	}) or { panic('minimize any failed') }
	assert stats_any.minimized_len == 2
	rep_any := min_any.replay(t) or { panic('replay min_any failed') }
	assert rep_any.status == .crash
	assert rep_any.error_code == 200
	min_any.destroy()
	c_exact.destroy()

	// Unchanged minimization (0 shrinks succeeded) must return independently destroyable Case.
	mut c_unchanged := new_case(already_min, 64, s, 7, 1, 0, 100) or {
		panic('new_case unchanged')
	}
	mut min_unchanged, stats_unchanged := c_unchanged.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .exact_error_code
	}) or { panic('minimize unchanged failed') }
	assert stats_unchanged.steps_succeeded == 0
	assert stats_unchanged.minimized_len == 6
	c_unchanged.destroy()
	c_unchanged.destroy()
	assert min_unchanged.is_valid()
	min_unchanged.destroy()
	min_unchanged.destroy()

	// Target returning .unset on short input during minimize fails closed with err_invalid_input.
	t_unset2 := new_target(TargetConfig{
		target_id:       7
		target_version:  1
		max_input_bytes: 64
		func:            target_unset_on_short
	}) or { panic('new_target unset2') }
	mut c_u2 := new_case(two_bytes, 64, s, 7, 1, 0, 55) or { panic('new_case u2') }
	if _, _ := c_u2.minimize(t_unset2, MinimizeConfig{
		max_steps:    8
		max_attempts: 16
		crash_match:  .exact_error_code
	})
	{
		assert false
	} else {
		assert err.code() == err_invalid_input
		errors.destroy_error(err)
	}
	c_u2.destroy()
}

fn test_fuzz_run_empty_corpus_and_find_minimize_crash() {
	s := make_seed()
	t := new_target(TargetConfig{
		target_id:       1
		target_version:  1
		max_input_bytes: 32
		func:            target_bug_exact
	}) or { panic('new_target failed') }

	mut empty_corpus := new_corpus(CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     8
		max_input_bytes: 32
		max_total_bytes: 256
		dedup_policy:    .by_content
	}) or { panic('new_corpus empty') }

	if _ := run(t, mut empty_corpus, RunConfig{
		seed:                   s
		max_iterations:         10
		max_mutations_per_step: 2
		minimize_policy:        .disabled
		crash_stop_policy:      .stop_on_first
	})
	{
		assert false
	} else {
		assert err.code() == err_empty_corpus
		errors.destroy_error(err)
	}

	// Non-zero MinimizeConfig when disabled -> err_invalid_config.
	mut seed_in := bytes_from_str('BUG xy')
	mut bug_expected := bytes_from_str('BUG!')
	defer {
		free_buf(mut seed_in)
		free_buf(mut bug_expected)
	}
	if added_seed := empty_corpus.add(seed_in, 1, s) {
		assert added_seed
	} else {
		errors.destroy_error(err)
		assert false
	}
	if _ := run(t, mut empty_corpus, RunConfig{
		seed:                   s
		max_iterations:         10
		max_mutations_per_step: 2
		minimize_policy:        .disabled
		minimize:               MinimizeConfig{
			max_steps:    4
			max_attempts: 8
			crash_match:  .any_crash
		}
		crash_stop_policy:      .stop_on_first
	})
	{
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}

	// Run with minimization enabled to find and minimize "BUG!".
	run_seed := check.seed_from_u64(2026, .xoshiro256ss_v1) or { panic('seed 2026') }
	mut report := run(t, mut empty_corpus, RunConfig{
		seed:                   run_seed
		max_iterations:         2000
		max_mutations_per_step: 3
		minimize_policy:        .enabled
		minimize:               MinimizeConfig{
			max_steps:    64
			max_attempts: 256
			crash_match:  .exact_error_code
		}
		crash_stop_policy:      .stop_on_first
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert report.has_crash
	assert report.crash_error_code == 9001
	assert report.crash_case.is_valid()
	assert report.minimized_crash_len == 4
	assert bytes_equal(report.crash_case.bytes(), bug_expected)
	report.destroy()
	empty_corpus.destroy()
}

fn test_fuzz_run_continue_keep_first_and_dropped_interesting() {
	s := make_seed()
	t := new_target(TargetConfig{
		target_id:       5
		target_version:  1
		max_input_bytes: 16
		func:            target_multi_crash
	}) or { panic('new_target mc') }

	mut corpus := new_corpus(CorpusConfig{
		target_id:       5
		target_version:  1
		max_entries:     1
		max_input_bytes: 16
		max_total_bytes: 16
		dedup_policy:    .by_content
	}) or { panic('new_corpus mc') }

	mut seed_bytes := bytes_from_str('1234')
	defer {
		free_buf(mut seed_bytes)
	}
	if added_mc := corpus.add(seed_bytes, 1, s) {
		assert added_mc
	} else {
		errors.destroy_error(err)
		assert false
	}

	mut report := run(t, mut corpus, RunConfig{
		seed:                   s
		max_iterations:         12
		max_mutations_per_step: 2
		minimize_policy:        .disabled
		crash_stop_policy:      .continue_keep_first
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert report.iterations_run == 12
	assert report.has_crash
	assert report.crashes_found >= 2
	assert report.crash_case.is_valid()
	assert report.crash_error_code == report.crash_case.crash_error_code()
	report.destroy()

	// Test dropped_interesting when corpus is full (max_entries == 1).
	t_ok := new_target(TargetConfig{
		target_id:       5
		target_version:  1
		max_input_bytes: 16
		func:            target_ok
	}) or { panic('new_target ok') }
	mut rep2 := run(t_ok, mut corpus, RunConfig{
		seed:                   s
		max_iterations:         10
		max_mutations_per_step: 2
		minimize_policy:        .disabled
		crash_stop_policy:      .stop_on_first
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep2.dropped_interesting > 0
	rep2.destroy()
	corpus.destroy()
}

fn target_two_codes_distinct_cov(input []u8, _ voidptr) TargetOutcome {
	mut has_aa := false
	for i := 0; i + 1 < input.len; i++ {
		if input[i] == `A` && input[i + 1] == `A` {
			has_aa = true
			break
		}
	}
	if !has_aa {
		return TargetOutcome{
			status: .ok
		}
	}
	if input.len >= 6 {
		return TargetOutcome{
			status:        .crash
			coverage_hash: 0x1001
			error_code:    100
		}
	}
	return TargetOutcome{
		status:        .crash
		coverage_hash: 0x2002
		error_code:    200
	}
}

fn test_case_i32_bounds_and_encode_atomicity() {
	s := make_seed()
	mut payload := bytes_from_str('bounds')
	defer {
		free_buf(mut payload)
	}

	// min_i32 and max_i32 crash codes round-trip cleanly.
	extremes := [int(min_i32), int(max_i32)]!
	for i := 0; i < 2; i++ {
		code := extremes[i]
		mut c := new_case(payload, 32, s, 11, 2, 0xabcd, code) or {
			panic('new_case extreme failed')
		}
		need := c.encoded_size() or { panic('encoded_size failed') }
		mut frame := []u8{len: need}
		written := c.encode_into(mut frame) or { panic('encode_into failed') }
		assert written == need
		mut dec := decode_case(frame, 32) or { panic('decode_case failed') }
		assert dec.crash_error_code() == code
		assert bytes_equal(dec.bytes(), payload)
		dec.destroy()
		c.destroy()
		unsafe {
			frame.free()
		}
	}

	// Out-of-i32-range crash codes fail closed in new_case with err_invalid_input.
	bad_codes := [int(i64(max_i32) + 1), int(i64(min_i32) - 1)]!
	for i := 0; i < 2; i++ {
		if mut bad := new_case(payload, 32, s, 11, 2, 0xabcd, bad_codes[i]) {
			bad.destroy()
			assert false
		} else {
			assert err.code() == err_invalid_input
			errors.destroy_error(err)
		}
	}

	// Out-of-u32-range max_input_bytes rejected in new_target and new_corpus.
	over_u32 := int(u64(max_u32) + 1)
	if _ := new_target(TargetConfig{
		target_id:       1
		target_version:  1
		max_input_bytes: over_u32
		func:            target_ok
	})
	{
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}
	if mut bad_corp := new_corpus(CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     4
		max_input_bytes: over_u32
		max_total_bytes: over_u32
		dedup_policy:    .by_content
	})
	{
		bad_corp.destroy()
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}

	// encode_into leaves dst sentinel bytes untouched on error (buffer too small & out-of-range crash_code).
	mut c_ok := new_case(payload, 32, s, 11, 2, 0xabcd, 42) or { panic('new_case ok') }
	mut small_dst := []u8{len: 16, init: u8(0xa5)}
	defer {
		unsafe {
			small_dst.free()
		}
	}
	if _ := c_ok.encode_into(mut small_dst) {
		assert false
	} else {
		assert err.code() == err_buffer_too_small
		errors.destroy_error(err)
	}
	for b in small_dst {
		assert b == 0xa5
	}

	need_ok := c_ok.encoded_size() or { panic('encoded_size ok') }
	mut full_dst := []u8{len: need_ok, init: u8(0xa5)}
	defer {
		unsafe {
			full_dst.free()
		}
	}
	c_ok.crash_code = int(i64(max_i32) + 1)
	if _ := c_ok.encode_into(mut full_dst) {
		assert false
	} else {
		assert err.code() == err_invalid_input
		errors.destroy_error(err)
	}
	for b in full_dst {
		assert b == 0xa5
	}
	c_ok.destroy()
}

fn test_minimize_any_crash_updates_metadata_and_roundtrips() {
	s := make_seed()
	t := new_target(TargetConfig{
		target_id:       8
		target_version:  1
		max_input_bytes: 64
		func:            target_two_codes_distinct_cov
	}) or { panic('new_target failed') }

	mut padded := bytes_from_str('xyAAzw12')
	defer {
		free_buf(mut padded)
	}
	mut c_any := new_case(padded, 64, s, 8, 1, 0x1001, 100) or { panic('new_case') }

	mut min_any, stats_any := c_any.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .any_crash
	}) or { panic('minimize any failed') }
	assert stats_any.minimized_len == 2

	rep := min_any.replay(t) or { panic('replay min_any failed') }
	assert rep.status == .crash
	assert rep.error_code == 200
	assert rep.coverage_hash == 0x2002
	assert min_any.crash_error_code() == rep.error_code
	assert min_any.coverage_hash() == rep.coverage_hash

	// Re-minimizing under .exact_error_code succeeds because crash_error_code() was updated.
	mut remin, remin_stats := min_any.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .exact_error_code
	}) or { panic('re-minimize exact failed') }
	assert remin.len() == 2
	assert remin.crash_error_code() == 200
	assert remin.coverage_hash() == 0x2002
	assert remin_stats.steps_succeeded == 0

	// Survives encode_into / decode_case round-trip with updated metadata.
	need := min_any.encoded_size() or { panic('encoded_size') }
	mut frame := []u8{len: need}
	defer {
		unsafe {
			frame.free()
		}
	}
	_ = min_any.encode_into(mut frame) or { panic('encode_into') }
	mut dec := decode_case(frame, 64) or { panic('decode_case') }
	assert dec.crash_error_code() == 200
	assert dec.coverage_hash() == 0x2002
	assert bytes_equal(dec.bytes(), min_any.bytes())

	dec.destroy()
	remin.destroy()
	min_any.destroy()
	c_any.destroy()
}

fn test_fuzz_run_uses_corpus_cap_not_huge_target_cap_and_crash_seed_reproduces() {
	s := make_seed()
	// Target allows 1 GiB (1 << 30), while corpus caps inputs at 64 bytes.
	t := new_target(TargetConfig{
		target_id:       12
		target_version:  1
		max_input_bytes: 1 << 30
		func:            target_bug_exact
	}) or { panic('new_target huge failed') }

	mut corpus := new_corpus(CorpusConfig{
		target_id:       12
		target_version:  1
		max_entries:     4
		max_input_bytes: 64
		max_total_bytes: 256
		dedup_policy:    .by_content
	}) or { panic('new_corpus small failed') }

	mut seed_a := bytes_from_str('BUG xy')
	mut seed_b := bytes_from_str('123456')
	defer {
		free_buf(mut seed_a)
		free_buf(mut seed_b)
	}
	if added_a := corpus.add(seed_a, 1, s) {
		assert added_a
	} else {
		errors.destroy_error(err)
		assert false
	}
	if added_b := corpus.add(seed_b, 2, s) {
		assert added_b
	} else {
		errors.destroy_error(err)
		assert false
	}

	run_seed := check.seed_from_u64(2026, .xoshiro256ss_v1) or { panic('seed 2026') }
	mut report := run(t, mut corpus, RunConfig{
		seed:                   run_seed
		max_iterations:         2000
		max_mutations_per_step: 3
		minimize_policy:        .disabled
		crash_stop_policy:      .stop_on_first
	}) or {
		errors.destroy_error(err)
		corpus.destroy()
		assert false
		return
	}
	assert report.has_crash
	assert report.crash_seed.is_valid()
	assert report.crash_case.seed() == report.crash_seed

	// Reproduce the exact crashing iteration using report.crash_seed.
	mut_s, pick_s := report.crash_seed.split() or { panic('split crash_seed') }
	mut pick_rng := pick_s.rng() or { panic('rng pick_s') }
	idx := int(pick_rng.next_u64_bounded(u64(corpus.len())) or { panic('pick idx') })
	splice_idx := int(pick_rng.next_u64_bounded(u64(corpus.len())) or { panic('pick splice') })
	mut mutator := new_mutator(MutatorConfig{
		seed:                   mut_s
		max_input_bytes:        corpus.max_input_bytes()
		max_mutations_per_step: 3
	}) or { panic('new_mutator repro') }
	mut dst := []u8{len: corpus.max_input_bytes()}
	defer {
		unsafe {
			dst.free()
		}
	}
	src_slice := corpus.at(idx) or { panic('corpus.at idx') }
	splice_slice := corpus.at(splice_idx) or { panic('corpus.at splice') }
	mr := mutator.next_into(src_slice, splice_slice, mut dst) or { panic('next_into repro') }
	assert bytes_equal(dst[..mr.out_len], report.crash_case.bytes())

	report.destroy()
	corpus.destroy()
}

fn target_scattered_3(input []u8, _ voidptr) TargetOutcome {
	mut stage := 0
	for b in input {
		if stage == 0 && b == u8(`X`) {
			stage = 1
		} else if stage == 1 && b == u8(`Y`) {
			stage = 2
		} else if stage == 2 && b == u8(`Z`) {
			return TargetOutcome{
				status:        .crash
				coverage_hash: 0x3333
				error_code:    303
			}
		}
	}
	return TargetOutcome{
		status:        .ok
		coverage_hash: 1
	}
}

fn target_non_monotonic_fuzz(input []u8, _ voidptr) TargetOutcome {
	mut has_a := false
	mut c_count := 0
	for b in input {
		if b == u8(`A`) {
			has_a = true
		} else if b == u8(`C`) {
			c_count++
		}
	}
	if has_a && (c_count % 2 == 0) {
		return TargetOutcome{
			status:        .crash
			coverage_hash: 0x4444
			error_code:    404
		}
	}
	return TargetOutcome{
		status:        .ok
		coverage_hash: 1
	}
}

fn test_case_minimize_scattered_multi_token_and_non_monotonic() {
	s := make_seed()
	t3 := new_target(TargetConfig{
		target_id:       33
		target_version:  1
		max_input_bytes: 256
		func:            target_scattered_3
	}) or { panic('new_target t3') }

	mut buf := []u8{len: 256, init: u8(`.`)}
	buf[20] = u8(`X`)
	buf[128] = u8(`Y`)
	buf[230] = u8(`Z`)
	defer {
		unsafe { buf.free() }
	}
	mut c3 := new_case(buf, 256, s, 33, 1, 0x3333, 303) or { panic('new_case c3') }
	defer {
		c3.destroy()
	}
	mut min3, stats3 := c3.minimize(t3, MinimizeConfig{
		max_steps:    200
		max_attempts: 200
		crash_match:  .exact_error_code
	}) or { panic('minimize c3') }
	defer {
		min3.destroy()
	}
	assert !stats3.budget_exhausted
	assert stats3.minimized_len == 3
	assert stats3.attempts_run < 120
	b3 := min3.bytes()
	assert b3[0] == u8(`X`) && b3[1] == u8(`Y`) && b3[2] == u8(`Z`)

	// Non-monotonic [C, ., ., A, ., ., C] shrinks to "A" via subset-on-stall.
	tnm := new_target(TargetConfig{
		target_id:       34
		target_version:  1
		max_input_bytes: 32
		func:            target_non_monotonic_fuzz
	}) or { panic('new_target tnm') }
	mut nm := []u8{len: 7, init: u8(`.`)}
	nm[0] = u8(`C`)
	nm[3] = u8(`A`)
	nm[6] = u8(`C`)
	defer {
		unsafe { nm.free() }
	}
	mut cnm := new_case(nm, 32, s, 34, 1, 0x4444, 404) or { panic('new_case cnm') }
	defer {
		cnm.destroy()
	}
	mut min_nm, stats_nm := cnm.minimize(tnm, MinimizeConfig{
		max_steps:    64
		max_attempts: 128
		crash_match:  .exact_error_code
	}) or { panic('minimize cnm') }
	defer {
		min_nm.destroy()
	}
	assert !stats_nm.budget_exhausted
	assert stats_nm.minimized_len == 1
	assert min_nm.bytes()[0] == u8(`A`)
}

fn test_max_input_bytes_below_v_slice_sentinel() {
	s := make_seed()
	// V 0.5.3 array.slice treats end == max_i32 as a sentinel for a.len;
	// payload lengths where full encoded frame (header + payload + crc) >= max_i32 must fail closed.
	bad_limit := int(max_i32) - case_frame_min_len
	if _ := new_target(TargetConfig{
		target_id:       1
		target_version:  1
		max_input_bytes: bad_limit
		func:            target_ok
	}) {
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}
	if mut bad_corp := new_corpus(CorpusConfig{
		target_id:       1
		target_version:  1
		max_entries:     2
		max_input_bytes: bad_limit
		max_total_bytes: bad_limit
		dedup_policy:    .by_content
	}) {
		bad_corp.destroy()
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}
	if _ := new_mutator(MutatorConfig{
		seed:                   s
		max_input_bytes:        bad_limit
		max_mutations_per_step: 1
	}) {
		assert false
	} else {
		assert err.code() == err_invalid_config
		errors.destroy_error(err)
	}
	// Exact upper bound leaves full encoded frame length strictly below max_i32.
	exact_limit := int(max_i32) - case_frame_min_len - 1
	assert exact_limit + case_frame_min_len < int(max_i32)
	t_ok := new_target(TargetConfig{
		target_id:       1
		target_version:  1
		max_input_bytes: exact_limit
		func:            target_ok
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert t_ok.is_valid() && t_ok.max_input_bytes() == exact_limit
}

fn test_mutator_swap_chunk_preserves_multiset_and_full_insert_reports_byte_flip() {
	mut inp := []u8{len: 4}
	inp[0] = 0
	inp[1] = 1
	inp[2] = 2
	inp[3] = 3
	mut dst := []u8{len: 4}
	defer {
		unsafe {
			inp.free()
			dst.free()
		}
	}

	mut saw_swap := false
	mut saw_full_flip := false
	for sv := u64(1); sv <= 512; sv++ {
		s := check.seed_from_u64(sv, .xoshiro256ss_v1) or { panic('seed') }
		mut m := new_mutator(MutatorConfig{
			seed:                   s
			max_input_bytes:        4
			max_mutations_per_step: 1
		}) or { panic('mutator') }
		res := m.next_into(inp, []u8{}, mut dst) or { panic('next_into') }
		if res.last_op == .swap_chunk {
			saw_swap = true
			assert res.out_len == 4
			mut counts := [4]int{}
			for i := 0; i < 4; i++ {
				assert dst[i] < 4
				counts[dst[i]]++
			}
			for v := 0; v < 4; v++ {
				assert counts[v] == 1
			}
		}
		// Full-buffer input cannot insert bytes; fallback must not claim .insert_bytes.
		assert res.last_op != .insert_bytes
		if res.last_op == .byte_flip {
			saw_full_flip = true
		}
	}
	assert saw_swap
	assert saw_full_flip
}
