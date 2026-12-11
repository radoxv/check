module fuzz

import base.errors
import check
import kernels.bits

fn law_target_bug_marker(input []u8, _ voidptr) TargetOutcome {
	if input.len >= 4 {
		for i := 0; i <= input.len - 4; i++ {
			if input[i] == `B` && input[i + 1] == `U` && input[i + 2] == `G`
				&& input[i + 3] == `!` {
				return TargetOutcome{
					status:        .crash
					coverage_hash: 0xfeedface
					error_code:    4242
				}
			}
		}
	}
	return TargetOutcome{
		status:        .ok
		coverage_hash: u64(input.len + 1)
	}
}

fn oracle_contains_bytes(haystack []u8, needle []u8) bool {
	if needle.len == 0 {
		return true
	}
	if haystack.len < needle.len {
		return false
	}
	for i := 0; i <= haystack.len - needle.len; i++ {
		mut ok := true
		for j := 0; j < needle.len; j++ {
			if haystack[i + j] != needle[j] {
				ok = false
				break
			}
		}
		if ok {
			return true
		}
	}
	return false
}

fn test_law_case_frame_roundtrip_and_single_bit_flip_integrity() {
	base_seed := check.seed_from_u64(0x9988776655443322, .xoshiro256ss_v1) or {
		panic('seed_from_u64 failed')
	}
	mut rng := base_seed.rng() or { panic('rng failed') }
	max_input := 64
	mut payload_buf := []u8{len: max_input}
	mut frame_buf := []u8{len: 52 + max_input + 4}
	defer {
		unsafe {
			payload_buf.free()
			frame_buf.free()
		}
	}

	for trial := 0; trial < 20; trial++ {
		plen := int(rng.next_u64_bounded(u64(max_input + 1)) or { panic('bounded') })
		for i := 0; i < plen; i++ {
			payload_buf[i] = u8(rng.next_u64_bounded(256) or { panic('byte') })
		}
		t_seed := base_seed.derive(u64(trial)) or { panic('derive') }
		cov := rng.next_u64() or { panic('cov') }
		mut c := new_case(unsafe { payload_buf[..plen] }, max_input, t_seed, u64(100 + trial),
			u32(trial + 1), cov, trial - 10) or { panic('new_case') }

		n := c.encode_into(mut frame_buf) or {
			c.destroy()
			panic('encode_into')
		}
		assert n == 52 + plen + 4

		// Independent CRC32C oracle check.
		expected_crc := bits.crc32c(unsafe { frame_buf[..52 + plen] })
		actual_crc := read_le_u32(frame_buf, 52 + plen)
		assert expected_crc == actual_crc

		mut dec := decode_case(unsafe { frame_buf[..n] }, max_input) or {
			c.destroy()
			panic('decode_case')
		}
		assert dec.len() == plen
		assert bytes_equal(dec.bytes(), unsafe { payload_buf[..plen] })
		assert dec.target_id() == u64(100 + trial)
		assert dec.target_version() == u32(trial + 1)
		assert dec.coverage_hash() == cov
		assert dec.crash_error_code() == trial - 10
		assert dec.seed().lo() == t_seed.lo()
		assert dec.seed().hi() == t_seed.hi()
		dec.destroy()
		c.destroy()

		// Flipping a single bit at selected positions across header, payload, and CRC must fail.
		positions := [0, 4, 20, 44, 52 + (plen / 2), n - 1]!
		for idx_p := 0; idx_p < 6; idx_p++ {
			pos := positions[idx_p]
			if pos < n {
				frame_buf[pos] ^= 0x04
				if mut bad := decode_case(unsafe { frame_buf[..n] }, max_input) {
					bad.destroy()
					assert false
				} else {
					assert err.code() == err_corrupt_case
					errors.destroy_error(err)
				}
				frame_buf[pos] ^= 0x04
			}
		}
	}
}

fn test_law_mutator_determinism_bounds_and_atomicity() {
	seed := check.seed_from_u64(1337, .pcg32_v1) or { panic('seed failed') }
	max_bytes := 48
	mut m1 := new_mutator(MutatorConfig{
		seed:                   seed
		max_input_bytes:        max_bytes
		max_mutations_per_step: 4
	}) or { panic('new_mutator 1') }
	mut m2 := new_mutator(MutatorConfig{
		seed:                   seed
		max_input_bytes:        max_bytes
		max_mutations_per_step: 4
	}) or { panic('new_mutator 2') }

	mut input := []u8{len: 10}
	mut splice := []u8{len: 6}
	mut dst1 := []u8{len: max_bytes}
	mut dst2 := []u8{len: max_bytes}
	defer {
		unsafe {
			input.free()
			splice.free()
			dst1.free()
			dst2.free()
		}
	}
	for i := 0; i < 10; i++ {
		input[i] = u8(i + 1)
	}
	for i := 0; i < 6; i++ {
		splice[i] = u8(0xaa + i * 0x11)
	}

	// Undersized dst must fail with err_buffer_too_small without advancing m1 RNG state.
	mut tiny := []u8{len: 8}
	defer {
		unsafe {
			tiny.free()
		}
	}
	tiny[0] = 0x77
	if _ := m1.next_into(input, splice, mut tiny) {
		assert false
	} else {
		assert err.code() == err_buffer_too_small
		errors.destroy_error(err)
	}
	assert tiny[0] == 0x77

	mut seen_ops := [8]bool{}
	for _ in 0 .. 120 {
		r1 := m1.next_into(input, splice, mut dst1) or { panic('m1 next_into') }
		r2 := m2.next_into(input, splice, mut dst2) or { panic('m2 next_into') }
		assert r1.out_len == r2.out_len
		assert r1.last_op == r2.last_op
		assert r1.mutations_applied == r2.mutations_applied
		assert r1.out_len >= 0 && r1.out_len <= max_bytes
		assert bytes_equal(unsafe { dst1[..r1.out_len] }, unsafe { dst2[..r2.out_len] })
		seen_ops[int(r1.last_op)] = true
	}

	// Verify all 7 mutation operators were exercised.
	for op_i := 1; op_i <= 7; op_i++ {
		assert seen_ops[op_i]
	}
}

struct RefEntry {
mut:
	data []u8
}

fn test_law_corpus_budget_conservation_vs_reference_set() {
	seed := check.seed_from_u64(5150, .xoshiro256ss_v1) or { panic('seed failed') }
	mut rng := seed.rng() or { panic('rng failed') }
	max_entries := 12
	max_input := 10
	max_total := 48

	mut corpus := Corpus{}
	if c_res := new_corpus(CorpusConfig{
		target_id:       77
		target_version:  1
		max_entries:     max_entries
		max_input_bytes: max_input
		max_total_bytes: max_total
		dedup_policy:    .by_content
	})
	{
		corpus = c_res
	} else {
		errors.destroy_error(err)
		assert false
		return
	}

	// Independent reference set of unique byte payloads.
	mut ref_items := []RefEntry{cap: max_entries}
	defer {
		for i := 0; i < ref_items.len; i++ {
			if ref_items[i].data.cap > 0 {
				unsafe {
					ref_items[i].data.free()
				}
			}
			ref_items[i].data = []u8{}
		}
		if ref_items.cap > 0 {
			unsafe {
				ref_items.free()
			}
		}
	}
	mut ref_total := 0

	// Pool of 6 candidate patterns (repeated to trigger deduplication).
	mut buf := []u8{len: 10}
	defer {
		unsafe {
			buf.free()
		}
	}
	for step := 0; step < 30; step++ {
		pattern_id := int(rng.next_u64_bounded(6) or { panic('pat') })
		plen := 2 + (pattern_id * 2) % 8
		for i := 0; i < plen; i++ {
			buf[i] = u8((pattern_id * 31 + i) & 0xff)
		}
		cand := unsafe { buf[..plen] }
		mut in_ref := false
		for r in ref_items {
			if bytes_equal(r.data, cand) {
				in_ref = true
				break
			}
		}
		if in_ref {
			if added := corpus.add(cand, u64(step + 1), seed) {
				assert !added
			} else {
				errors.destroy_error(err)
				assert false
			}
		} else if ref_items.len >= max_entries {
			if _ := corpus.add(cand, u64(step + 1), seed) {
				assert false
			} else {
				assert err.code() == err_corpus_full
				errors.destroy_error(err)
			}
		} else if ref_total + plen > max_total {
			if _ := corpus.add(cand, u64(step + 1), seed) {
				assert false
			} else {
				assert err.code() == err_limit_exceeded
				errors.destroy_error(err)
			}
		} else {
			if added := corpus.add(cand, u64(step + 1), seed) {
				assert added
				ref_items << RefEntry{
					data: clone_bytes(cand)
				}
				ref_total += plen
			} else {
				errors.destroy_error(err)
				assert false
			}
		}
		assert corpus.len() == ref_items.len
		assert corpus.total_bytes() == ref_total
		assert corpus.len() <= max_entries
		assert corpus.total_bytes() <= max_total
	}
	corpus.destroy()
}

fn test_law_crash_minimization_preservation() {
	seed := check.seed_from_u64(8080, .xoshiro256ss_v1) or { panic('seed failed') }
	t := new_target(TargetConfig{
		target_id:       33
		target_version:  1
		max_input_bytes: 64
		func:            law_target_bug_marker
	}) or { panic('new_target') }

	mut padded := []u8{len: 11}
	padded[0] = 0x11
	padded[1] = 0x22
	padded[2] = 0x33
	padded[3] = `B`
	padded[4] = `U`
	padded[5] = `G`
	padded[6] = `!`
	padded[7] = 0x44
	padded[8] = 0x55
	padded[9] = 0x66
	padded[10] = 0x77
	mut marker := []u8{len: 4}
	marker[0] = `B`
	marker[1] = `U`
	marker[2] = `G`
	marker[3] = `!`
	defer {
		unsafe {
			padded.free()
			marker.free()
		}
	}
	mut c := new_case(padded, 64, seed, 33, 1, 0xfeedface, 4242) or { panic('new_case') }

	mut min_c, stats := c.minimize(t, MinimizeConfig{
		max_steps:    64
		max_attempts: 256
		crash_match:  .exact_error_code
	}) or { panic('minimize failed') }

	assert stats.minimized_len < stats.original_len
	assert stats.minimized_len == 4
	assert oracle_contains_bytes(min_c.bytes(), marker)

	outcome := min_c.replay(t) or { panic('replay min_c') }
	assert outcome.status == .crash
	assert outcome.error_code == 4242
	min_c.destroy()
	c.destroy()
}

fn verify_crash_seed_trial(t Target, mut corpus Corpus, r_seed check.Seed, mut dst []u8) {
	mut rep := run(t, mut corpus, RunConfig{
		seed:                   r_seed
		max_iterations:         500
		max_mutations_per_step: 2
		minimize_policy:        .disabled
		crash_stop_policy:      .stop_on_first
	}) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if rep.has_crash {
		mut_s, pick_s := rep.crash_seed.split() or { panic('split') }
		mut pr := pick_s.rng() or { panic('rng') }
		idx := int(pr.next_u64_bounded(u64(corpus.len())) or { panic('idx') })
		s_idx := int(pr.next_u64_bounded(u64(corpus.len())) or { panic('s_idx') })
		mut m := new_mutator(MutatorConfig{
			seed:                   mut_s
			max_input_bytes:        32
			max_mutations_per_step: 2
		}) or { panic('mutator') }
		a0 := corpus.at(idx) or { panic('at idx') }
		a1 := corpus.at(s_idx) or { panic('at s_idx') }
		mr := m.next_into(a0, a1, mut dst) or { panic('next_into') }
		assert bytes_equal(unsafe { dst[..mr.out_len] }, rep.crash_case.bytes())
	}
	rep.destroy()
}

fn test_law_crash_seed_reproduces_iteration_across_trials() {
	t := new_target(TargetConfig{
		target_id:       44
		target_version:  1
		max_input_bytes: 32
		func:            law_target_bug_marker
	}) or { panic('new_target') }
	init_seed := check.seed_from_u64(9001, .pcg32_v1) or { panic('seed') }

	mut corpus := new_corpus(CorpusConfig{
		target_id:       44
		target_version:  1
		max_entries:     2
		max_input_bytes: 32
		max_total_bytes: 64
		dedup_policy:    .by_content
	}) or { panic('new_corpus') }
	mut s0 := []u8{len: 5}
	s0[0] = `B`
	s0[1] = `U`
	s0[2] = `G`
	s0[3] = `x`
	s0[4] = `y`
	defer {
		unsafe {
			s0.free()
		}
	}
	if added := corpus.add(s0, 1, init_seed) {
		assert added
	} else {
		errors.destroy_error(err)
		corpus.destroy()
		assert false
		return
	}

	mut dst := []u8{len: 32}
	defer {
		unsafe {
			dst.free()
		}
	}
	s1 := init_seed.derive(1) or { panic('derive 1') }
	s2 := init_seed.derive(2) or { panic('derive 2') }
	s3 := init_seed.derive(3) or { panic('derive 3') }
	verify_crash_seed_trial(t, mut corpus, s1, mut dst)
	verify_crash_seed_trial(t, mut corpus, s2, mut dst)
	verify_crash_seed_trial(t, mut corpus, s3, mut dst)
	corpus.destroy()
}
