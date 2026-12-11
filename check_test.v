module check

import base.errors
import kernels.random
import math

fn expect_err_code(err IError, expected_code int) {
	code := errors.code_of(err)
	errors.destroy_error(err)
	assert code == expected_code
}

fn test_seed_basics_and_fail_closed() {
	assert version == '0.1.0'
	assert seed_text_max_len == 49

	zero := Seed{}
	assert !zero.is_valid()
	if _ := zero.rng() {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _, _ := zero.split() {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := zero.derive(0) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	mut buf := []u8{len: 64}
	defer {
		unsafe { buf.free() }
	}
	if _ := zero.format_hex_into(mut buf) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}

	if _ := new_seed(1, 2, .unset) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := seed_from_u64(42, .unset) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	s := new_seed(42, 7, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert s.is_valid()
	assert s.lo() == 42
	assert s.hi() == 7
	assert s.algorithm() == .xoshiro256ss_v1

	mut small := []u8{len: 48}
	defer {
		unsafe { small.free() }
	}
	if _ := s.format_hex_into(mut small) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	n := s.format_hex_into(mut buf) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert n == 49
	s_str := buf[..n].bytestr()
	parsed := parse_seed(s_str) or {
		unsafe { s_str.free() }
		errors.destroy_error(err)
		assert false
		return
	}
	unsafe { s_str.free() }
	assert parsed.lo() == 42
	assert parsed.hi() == 7
	assert parsed.algorithm() == .xoshiro256ss_v1
}

fn test_parse_seed_rejects_malformed() {
	bad_inputs := [
		'',
		'pcg32_v1:zzzz:0000',
		'pcg32_v1:0000000000000001:0000000000000002x',
		'unknown_v1:0000000000000001:0000000000000002',
		'xoshiro256ss_v1:0000000000000001:000000000000000g',
		'pcg32_v1-0000000000000001-0000000000000002',
		'pcg32_v1:000000000000000A:0000000000000002',
		'xoshiro256ss_v1:0000000000000001:ABCDEF0123456789',
	]!
	for bad in bad_inputs {
		if _ := parse_seed(bad) {
			assert false
		} else {
			expect_err_code(err, err_invalid_seed_text)
		}
	}
}

fn test_edge_bias_and_gen_validation() {
	ub := uniform_bias()
	ub.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}
	eb := edge_weighted_bias(250) or {
		errors.destroy_error(err)
		assert false
		return
	}
	eb.validate() or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := edge_weighted_bias(0) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := edge_weighted_bias(501) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (EdgeBias{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (EdgeBias{
		policy:        .uniform_only
		edge_permille: 10
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	if _ := new_gen[int](unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	zero_gen := Gen[int]{}
	assert !zero_gen.is_valid()
	s := seed_from_u64(11, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := zero_gen.sample(s, 0) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
}

fn sample_i64_gen(mut rng random.Rng, size int, _ voidptr) !i64 {
	hi := i64(size) + 10
	return sample_i64(mut rng, 0, hi, uniform_bias())
}

fn test_samplers_boundaries_and_error_atomicity() {
	s := seed_from_u64(101, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rng := s.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut ctrl := s.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}

	// Inverted range must fail closed without advancing rng
	if _ := sample_i64(mut rng, 10, -5, uniform_bias()) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	assert (rng.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == (ctrl.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	})

	// Weighted index overflow must fail closed without advancing rng
	mut ov_weights := []u64{len: 2}
	ov_weights[0] = max_u64 - 1
	ov_weights[1] = 10
	defer {
		unsafe { ov_weights.free() }
	}
	if _ := sample_weighted_index(mut rng, ov_weights) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	empty_w := []u64{}
	if _ := sample_weighted_index(mut rng, empty_w) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	mut zero_w := []u64{len: 2}
	defer {
		unsafe { zero_w.free() }
	}
	if _ := sample_weighted_index(mut rng, zero_w) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	assert (rng.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == (ctrl.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	})

	// sample_f64 policy checks
	if _ := sample_f64(mut rng, 0.0, 1.0, .include_specials, uniform_bias()) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := sample_f64(mut rng, math.nan(), 1.0, .finite_only, uniform_bias()) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	assert (rng.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == (ctrl.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	})

	// sample_bytes_into and sample_ascii_into sentinel preservation on error
	mut dst := []u8{len: 8, init: u8(0xa5)}
	defer {
		unsafe { dst.free() }
	}
	if _ := sample_bytes_into(mut rng, 2, 16, mut dst) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	for b in dst {
		assert b == u8(0xa5)
	}
	if _ := sample_ascii_into(mut rng, 5, 2, mut dst) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	for b in dst {
		assert b == u8(0xa5)
	}
	assert (rng.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	}) == (ctrl.next_u64() or {
		errors.destroy_error(err)
		assert false
		return
	})

	// Valid ascii range check
	ascii_n := sample_ascii_into(mut rng, 4, 8, mut dst) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert ascii_n >= 4 && ascii_n <= 8
	for i in 0 .. ascii_n {
		assert dst[i] >= 32 && dst[i] <= 126
	}
}

fn test_shrink_bytes_into_buffer_and_exhaustion() {
	mut src := []u8{len: 3}
	src[0] = 10
	src[1] = 20
	src[2] = 30
	defer {
		unsafe { src.free() }
	}
	mut tiny := []u8{len: 1}
	defer {
		unsafe { tiny.free() }
	}
	if _, _ := shrink_bytes_into(src, 1, mut tiny) {
		// attempt 1 is half (len 1), so len 1 fits; attempt 2 is second half (len 2)
	} else {
		errors.destroy_error(err)
		assert false
	}
	if _, _ := shrink_bytes_into(src, 2, mut tiny) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}

	mut out := []u8{len: 8}
	defer {
		unsafe { out.free() }
	}
	mut attempt := 0
	mut count := 0
	for {
		len, ok := shrink_bytes_into(src, attempt, mut out) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if !ok {
			break
		}
		assert len <= src.len
		count++
		attempt++
	}
	assert count > 0
}

// Instrumented owned payload for -gc none leak and single-owner testing
struct OwnedBuf {
mut:
	data []u8
}

struct OwnedStats {
mut:
	allocs int
	drops  int
}

fn gen_owned_buf(mut rng random.Rng, size int, user_data voidptr) !OwnedBuf {
	mut st := unsafe { &OwnedStats(user_data) }
	n := 4 + (size % 8)
	mut buf := []u8{len: n}
	mut ok := false
	defer {
		if !ok && buf.cap > 0 {
			unsafe { buf.free() }
		}
	}
	for i in 0 .. n {
		buf[i] = u8(rng.next_u64_bounded(256)!)
	}
	st.allocs++
	ok = true
	return OwnedBuf{
		data: buf
	}
}

fn shrink_owned_buf(current OwnedBuf, attempt int, user_data voidptr) ?OwnedBuf {
	if current.data.len <= 1 {
		return none
	}
	mut out := []u8{len: current.data.len}
	new_len, ok := shrink_bytes_into(current.data, attempt, mut out) or {
		errors.destroy_error(err)
		unsafe { out.free() }
		return none
	}
	if !ok {
		unsafe { out.free() }
		return none
	}
	mut trimmed := []u8{len: new_len}
	for i in 0 .. new_len {
		trimmed[i] = out[i]
	}
	unsafe { out.free() }
	mut st := unsafe { &OwnedStats(user_data) }
	st.allocs++
	return OwnedBuf{
		data: trimmed
	}
}

fn drop_owned_buf(mut b OwnedBuf) {
	if b.data.cap > 0 {
		unsafe { b.data.free() }
	}
	b.data = []u8{}
}

fn drop_owned_buf_counted(mut b OwnedBuf) {
	// For counted tests we embed a pointer or use a global? No globals needed:
	// We can store a pointer to OwnedStats inside OwnedBuf!
	drop_owned_buf(mut b)
}

struct TrackedBuf {
mut:
	data  []u8
	stats &OwnedStats = unsafe { nil }
}

fn gen_tracked_buf(mut rng random.Rng, size int, user_data voidptr) !TrackedBuf {
	mut st := unsafe { &OwnedStats(user_data) }
	n := 4 + (size % 8)
	mut buf := []u8{len: n}
	mut ok := false
	defer {
		if !ok && buf.cap > 0 {
			unsafe { buf.free() }
		}
	}
	for i in 0 .. n {
		buf[i] = u8(rng.next_u64_bounded(256)!)
	}
	st.allocs++
	ok = true
	return TrackedBuf{
		data:  buf
		stats: st
	}
}

fn shrink_tracked_buf(current TrackedBuf, attempt int, user_data voidptr) ?TrackedBuf {
	if current.data.len <= 1 {
		return none
	}
	mut out := []u8{len: current.data.len}
	new_len, ok := shrink_bytes_into(current.data, attempt, mut out) or {
		errors.destroy_error(err)
		unsafe { out.free() }
		return none
	}
	if !ok {
		unsafe { out.free() }
		return none
	}
	mut trimmed := []u8{len: new_len}
	for i in 0 .. new_len {
		trimmed[i] = out[i]
	}
	unsafe { out.free() }
	mut st := unsafe { &OwnedStats(user_data) }
	st.allocs++
	return TrackedBuf{
		data:  trimmed
		stats: st
	}
}

fn drop_tracked_buf(mut b TrackedBuf) {
	if b.data.cap > 0 {
		unsafe { b.data.free() }
	}
	b.data = []u8{}
	if b.stats != unsafe { nil } {
		b.stats.drops++
		b.stats = unsafe { nil }
	}
}

fn prop_tracked_always_pass(_ TrackedBuf, _ voidptr) Verdict {
	return verdict_pass()
}

fn prop_tracked_discard_even(b TrackedBuf, _ voidptr) Verdict {
	if b.data.len > 0 && (b.data[0] % 2) == 0 {
		return verdict_discard()
	}
	return verdict_pass()
}

fn prop_tracked_fail_len_ge_2(b TrackedBuf, _ voidptr) Verdict {
	if b.data.len >= 2 {
		return verdict_fail(700)
	}
	return verdict_pass()
}

fn prop_tracked_unset(_ TrackedBuf, _ voidptr) Verdict {
	return Verdict{}
}

fn test_property_owned_drop_lifetimes() {
	s := seed_from_u64(555, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// 1. Pass-only run
	mut st1 := OwnedStats{}
	gen1 := new_gen[TrackedBuf](gen_tracked_buf, &st1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr1 := new_shrinker[TrackedBuf](shrink_tracked_buf, &st1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rep1 := run_property[TrackedBuf](PropertyConfig{
		seed:           s
		cases:          10
		max_discards:   5
		min_size:       0
		max_size:       10
		shrink_policy:  .disabled
		value_lifetime: .owned_drop
	}, gen1, prop_tracked_always_pass, shr1, drop_tracked_buf, &st1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep1.passed
	assert st1.allocs == 10
	assert st1.drops == 10
	rep1.destroy()
	rep1.destroy()

	// 2. Discards + pass run
	mut st2 := OwnedStats{}
	gen2 := new_gen[TrackedBuf](gen_tracked_buf, &st2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rep2 := run_property[TrackedBuf](PropertyConfig{
		seed:           s
		cases:          5
		max_discards:   30
		min_size:       0
		max_size:       10
		shrink_policy:  .disabled
		value_lifetime: .owned_drop
	}, gen2, prop_tracked_discard_even, shr1, drop_tracked_buf, &st2) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep2.passed
	assert st2.allocs == st2.drops
	rep2.destroy()

	// 3. Falsified with shrinks, then destroy()
	mut st3 := OwnedStats{}
	gen3 := new_gen[TrackedBuf](gen_tracked_buf, &st3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr3 := new_shrinker[TrackedBuf](shrink_tracked_buf, &st3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rep3 := run_property[TrackedBuf](PropertyConfig{
		seed:                s
		cases:               10
		max_discards:        5
		min_size:            0
		max_size:            10
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    20
		max_shrink_attempts: 40
		value_lifetime:      .owned_drop
	}, gen3, prop_tracked_fail_len_ge_2, shr3, drop_tracked_buf, &st3) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep3.status == .falsified
	assert rep3.counterexample.data.len == 2
	assert st3.allocs == st3.drops + 1
	rep3.destroy()
	assert st3.allocs == st3.drops
	rep3.destroy()
	assert st3.allocs == st3.drops

	// 4. Budget-exhausted shrink exit
	mut st4 := OwnedStats{}
	gen4 := new_gen[TrackedBuf](gen_tracked_buf, &st4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr4 := new_shrinker[TrackedBuf](shrink_tracked_buf, &st4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rep4 := run_property[TrackedBuf](PropertyConfig{
		seed:                s
		cases:               10
		max_discards:        5
		min_size:            0
		max_size:            10
		shrink_policy:       .enabled
		shrink_match:        .any_fail
		max_shrink_steps:    1
		max_shrink_attempts: 1
		value_lifetime:      .owned_drop
	}, gen4, prop_tracked_fail_len_ge_2, shr4, drop_tracked_buf, &st4) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep4.shrink_budget_exhausted
	rep4.destroy()
	assert st4.allocs == st4.drops

	// 5. property() error wrapper destroys owned counterexample
	mut st5 := OwnedStats{}
	gen5 := new_gen[TrackedBuf](gen_tracked_buf, &st5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr5 := new_shrinker[TrackedBuf](shrink_tracked_buf, &st5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := property[TrackedBuf](PropertyConfig{
		seed:                s
		cases:               10
		max_discards:        5
		min_size:            0
		max_size:            10
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    10
		max_shrink_attempts: 20
		value_lifetime:      .owned_drop
	}, gen5, prop_tracked_fail_len_ge_2, shr5, drop_tracked_buf, &st5) {
		assert false
	} else {
		expect_err_code(err, err_property_failed)
	}
	assert st5.allocs == st5.drops

	// 6. Unset verdict drops owned value before returning err_invalid_verdict
	mut st6 := OwnedStats{}
	gen6 := new_gen[TrackedBuf](gen_tracked_buf, &st6) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := run_property[TrackedBuf](PropertyConfig{
		seed:           s
		cases:          5
		max_discards:   0
		min_size:       0
		max_size:       5
		shrink_policy:  .disabled
		value_lifetime: .owned_drop
	}, gen6, prop_tracked_unset, shr1, drop_tracked_buf, &st6) {
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}
	assert st6.allocs == st6.drops
}

fn prop_i64_lt_50(v i64, _ voidptr) Verdict {
	if v >= 50 {
		if v == 50 {
			return verdict_fail(700)
		}
		return verdict_fail(700)
	}
	return verdict_pass()
}

fn shrink_i64_zero(cur i64, attempt int, _ voidptr) ?i64 {
	return shrink_i64_toward(cur, 0, attempt)
}

fn gen_always_fail_i64(mut _ random.Rng, _ int, _ voidptr) !i64 {
	return error('boom')
}

fn gen_seq_i64(mut rng random.Rng, size int, user_data voidptr) !i64 {
	mut st := unsafe { &OwnedStats(user_data) }
	idx := st.allocs
	st.allocs = idx + 1
	_ = size
	_ = rng.next_u64()!
	return i64(idx)
}

fn prop_discard_first_n(v i64, user_data voidptr) Verdict {
	limit := unsafe { *(&int(user_data)) }
	if v < i64(limit) {
		return verdict_discard()
	}
	return verdict_pass()
}

fn prop_fail_ge_1_code_700(v i64, _ voidptr) Verdict {
	if v >= 1 {
		return verdict_fail(700)
	}
	return verdict_pass()
}

fn prop_fail_all_code_700(_ i64, _ voidptr) Verdict {
	return verdict_fail(700)
}

fn gen_const_1(mut _ random.Rng, _ int, _ voidptr) !i64 {
	return i64(1)
}

fn gen_const_8(mut _ random.Rng, _ int, _ voidptr) !i64 {
	return i64(8)
}

fn test_samplers_f64_bool_weighted_and_sample_from() {
	s := seed_from_u64(31415, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut rng := unsafe { &random.Rng(malloc_noscan(int(sizeof(random.Rng)))) }
	defer {
		unsafe { free(rng) }
	}
	r_init := s.rng() or {
		errors.destroy_error(err)
		assert false
		return
	}
	unsafe {
		*rng = r_init
	}

	// Gen.sample_from valid and error cases
	gen := new_gen[i64](sample_i64_gen, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	v_sf := gen.sample_from(mut rng, 5) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert v_sf >= 0 && v_sf <= 15
	mut zero_rng := unsafe { &random.Rng(malloc_noscan(int(sizeof(random.Rng)))) }
	defer {
		unsafe { free(zero_rng) }
	}
	unsafe {
		*zero_rng = random.Rng{}
	}
	if _ := gen.sample_from(mut zero_rng, 0) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := (Gen[i64]{}).sample_from(mut rng, 0) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	if _ := gen.sample_from(mut rng, -1) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}

	// sample_bool
	mut trues := 0
	mut falses := 0
	for _ in 0 .. 1000 {
		b := sample_bool(mut rng) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if b {
			trues++
		} else {
			falses++
		}
	}
	assert trues > 400 && trues < 600
	assert falses > 400 && falses < 600

	// sample_f64: finite_only over [-max_f64, max_f64]
	for _ in 0 .. 200 {
		fv := sample_f64(mut rng, -math.max_f64, math.max_f64, .finite_only, uniform_bias()) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert math.is_finite(fv)
		assert fv >= -math.max_f64 && fv <= math.max_f64
	}

	// sample_f64: singleton low == high
	assert (sample_f64(mut rng, 3.5, 3.5, .finite_only, uniform_bias()) or {
		errors.destroy_error(err)
		assert false
		return
	}) == 3.5
	eb500 := edge_weighted_bias(500) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert (sample_f64(mut rng, 3.5, 3.5, .finite_only, eb500) or {
		errors.destroy_error(err)
		assert false
		return
	}) == 3.5

	// sample_f64: include_specials actually emits NaN, +Inf, -Inf, -0.0
	mut saw_nan := false
	mut saw_pinf := false
	mut saw_ninf := false
	mut saw_neg0 := false
	for _ in 0 .. 500 {
		fv := sample_f64(mut rng, -10.0, 10.0, .include_specials, eb500) or {
			errors.destroy_error(err)
			assert false
			return
		}
		if math.is_nan(fv) {
			saw_nan = true
		} else if math.is_inf(fv, 1) {
			saw_pinf = true
		} else if math.is_inf(fv, -1) {
			saw_ninf = true
		} else if math.f64_bits(fv) == u64(0x8000000000000000) {
			saw_neg0 = true
		}
	}
	assert saw_nan && saw_pinf && saw_ninf && saw_neg0

	// sample_weighted_index distribution for [1, 0, 3]
	mut w := []u64{len: 3}
	w[0] = 1
	w[1] = 0
	w[2] = 3
	defer {
		unsafe { w.free() }
	}
	mut w_counts := [3]int{}
	for _ in 0 .. 4000 {
		idx := sample_weighted_index(mut rng, w) or {
			errors.destroy_error(err)
			assert false
			return
		}
		assert idx >= 0 && idx < 3
		w_counts[idx]++
	}
	assert w_counts[1] == 0
	assert w_counts[0] > 800 && w_counts[0] < 1200
	assert w_counts[2] > 2700 && w_counts[2] < 3300
}

fn test_property_config_validation_and_discards() {
	s := seed_from_u64(42, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	gen := new_gen[i64](sample_i64_gen, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr := new_shrinker[i64](shrink_i64_zero, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}

	// All validate_property_config branches
	bad_cfgs := [
		PropertyConfig{
			seed:           Seed{}
			cases:          1
			shrink_policy:  .disabled
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          0
			shrink_policy:  .disabled
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			max_discards:   -1
			shrink_policy:  .disabled
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			min_size:       -1
			shrink_policy:  .disabled
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			min_size:       5
			max_size:       4
			shrink_policy:  .disabled
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			shrink_policy:  .unset
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			shrink_policy:  .disabled
			shrink_match:   .any_fail
			value_lifetime: .value_pod
		},
		PropertyConfig{
			seed:             s
			cases:            1
			shrink_policy:    .disabled
			max_shrink_steps: 1
			value_lifetime:   .value_pod
		},
		PropertyConfig{
			seed:                s
			cases:               1
			shrink_policy:       .disabled
			max_shrink_attempts: 1
			value_lifetime:      .value_pod
		},
		PropertyConfig{
			seed:                s
			cases:               1
			shrink_policy:       .enabled
			shrink_match:        .unset
			max_shrink_steps:    1
			max_shrink_attempts: 1
			value_lifetime:      .value_pod
		},
		PropertyConfig{
			seed:                s
			cases:               1
			shrink_policy:       .enabled
			shrink_match:        .any_fail
			max_shrink_steps:    0
			max_shrink_attempts: 1
			value_lifetime:      .value_pod
		},
		PropertyConfig{
			seed:                s
			cases:               1
			shrink_policy:       .enabled
			shrink_match:        .any_fail
			max_shrink_steps:    5
			max_shrink_attempts: 4
			value_lifetime:      .value_pod
		},
		PropertyConfig{
			seed:           s
			cases:          1
			shrink_policy:  .disabled
			value_lifetime: .unset
		},
	]!
	for bcfg in bad_cfgs {
		if _ := run_property[i64](bcfg, gen, prop_i64_lt_50, shr, unsafe { nil }, unsafe { nil }) {
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
	}
	// Uninitialized generator
	if _ := run_property[i64](PropertyConfig{
		seed:           s
		cases:          1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, Gen[i64]{}, prop_i64_lt_50, shr, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_uninitialized)
	}
	// Nil prop
	if _ := run_property[i64](PropertyConfig{
		seed:           s
		cases:          1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, gen, unsafe { nil }, shr, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	// Enabled shrinker with invalid shrinker
	if _ := run_property[i64](PropertyConfig{
		seed:                s
		cases:               1
		shrink_policy:       .enabled
		shrink_match:        .any_fail
		max_shrink_steps:    1
		max_shrink_attempts: 1
		value_lifetime:      .value_pod
	}, gen, prop_i64_lt_50, Shrinker[i64]{}, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	// value_pod with non-nil drop_fn
	mut st_pod := OwnedStats{}
	gen_pod_buf := new_gen[TrackedBuf](gen_tracked_buf, &st_pod) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr_pod_buf := new_shrinker[TrackedBuf](shrink_tracked_buf, &st_pod) or {
		errors.destroy_error(err)
		assert false
		return
	}
	if _ := run_property[TrackedBuf](PropertyConfig{
		seed:           s
		cases:          1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, gen_pod_buf, prop_tracked_always_pass, shr_pod_buf, drop_tracked_buf, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	// owned_drop with nil drop_fn
	if _ := run_property[TrackedBuf](PropertyConfig{
		seed:           s
		cases:          1
		shrink_policy:  .disabled
		value_lifetime: .owned_drop
	}, gen_pod_buf, prop_tracked_always_pass, shr_pod_buf, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// Exact max_discards boundary: 3 discards with max_discards=3 passes; 4 discards exhausts
	mut seq_st := OwnedStats{}
	seq_gen := new_gen[i64](gen_seq_i64, &seq_st) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut discard_limit := 3
	rep_ok := run_property[i64](PropertyConfig{
		seed:           s
		cases:          1
		max_discards:   3
		min_size:       0
		max_size:       1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, seq_gen, prop_discard_first_n, shr, unsafe { nil }, &discard_limit) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_ok.status == .passed && rep_ok.discards == 3

	seq_st.allocs = 0
	discard_limit = 4
	rep_ex := run_property[i64](PropertyConfig{
		seed:           s
		cases:          1
		max_discards:   3
		min_size:       0
		max_size:       1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, seq_gen, prop_discard_first_n, shr, unsafe { nil }, &discard_limit) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_ex.status == .exhausted_discards
	assert !rep_ex.passed
	assert rep_ex.discards == 4

	seq_st.allocs = 0
	if _ := property[i64](PropertyConfig{
		seed:           s
		cases:          1
		max_discards:   3
		min_size:       0
		max_size:       1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, seq_gen, prop_discard_first_n, shr, unsafe { nil }, &discard_limit) {
		assert false
	} else {
		expect_err_code(err, err_discards_exhausted)
	}

	// .generator_failed
	fail_gen := new_gen[i64](gen_always_fail_i64, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_gf := run_property[i64](PropertyConfig{
		seed:           s
		cases:          1
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, fail_gen, prop_i64_lt_50, shr, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_gf.status == .generator_failed
	assert !rep_gf.passed
}

fn test_property_max_int_size_and_shrink_budget_boundary() {
	s := seed_from_u64(99, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	gen := new_gen[i64](sample_i64_gen, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	shr := new_shrinker[i64](shrink_i64_zero, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	// min_size: 0, max_size: max_int must not overflow signed int under UBSan
	rep_big := run_property[i64](PropertyConfig{
		seed:           s
		cases:          5
		max_discards:   0
		min_size:       0
		max_size:       max_int
		shrink_policy:  .disabled
		value_lifetime: .value_pod
	}, gen, prop_i64_lt_50, shr, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_big.cases_run >= 1

	// Natural exhaustion on exact boundary step: 1 -> 0 (fails), 0 has no candidates -> false
	g1 := new_gen[i64](gen_const_1, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_nat := run_property[i64](PropertyConfig{
		seed:                s
		cases:               1
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    1
		max_shrink_attempts: 1
		value_lifetime:      .value_pod
	}, g1, prop_fail_all_code_700, shr, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_nat.status == .falsified
	assert rep_nat.shrink_steps == 1
	assert !rep_nat.shrink_budget_exhausted

	// Budget stop with remaining candidates: 8 -> 0 (passes), then 4 remains -> true
	g8 := new_gen[i64](gen_const_8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	rep_stop := run_property[i64](PropertyConfig{
		seed:                s
		cases:               1
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    1
		max_shrink_attempts: 1
		value_lifetime:      .value_pod
	}, g8, prop_fail_ge_1_code_700, shr, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_stop.status == .falsified
	assert rep_stop.shrink_budget_exhausted
}

struct HeapModel {
mut:
	log []u8
}

struct HeapSut {
mut:
	log []u8
}

struct HeapTracker {
mut:
	allocs int
	frees  int
}

fn heap_model_init(_ Seed, ud voidptr) !(HeapModel, HeapSut) {
	mut tr := unsafe { &HeapTracker(ud) }
	mut m_buf := []u8{cap: 16}
	mut s_buf := []u8{cap: 16}
	tr.allocs += 2
	return HeapModel{
		log: m_buf
	}, HeapSut{
		log: s_buf
	}
}

fn heap_model_gen(mut rng random.Rng, _ &HeapModel, _ int, _ voidptr) !u8 {
	return u8(rng.next_u64_bounded(4)!)
}

fn heap_model_step(mut m HeapModel, mut s HeapSut, cmd u8, _ voidptr) StepResult {
	m.log << cmd
	s.log << cmd
	if m.log.len >= 2 && m.log[m.log.len - 1] == 3 {
		return StepResult{
			outcome:      .mismatch
			failure_code: 902
		}
	}
	return StepResult{
		outcome:      .accepted
		failure_code: 0
	}
}

fn heap_model_destroy(mut m HeapModel, mut s HeapSut, ud voidptr) {
	mut tr := unsafe { &HeapTracker(ud) }
	if m.log.cap > 0 {
		unsafe { m.log.free() }
		tr.frees++
	}
	m.log = []u8{}
	if s.log.cap > 0 {
		unsafe { s.log.free() }
		tr.frees++
	}
	s.log = []u8{}
}

fn test_model_config_validation_and_heap_backed_state() {
	s := seed_from_u64(77, .pcg32_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut tr := HeapTracker{}

	// Validation branches
	bad_mcfgs := [
		ModelConfig{
			seed:               Seed{}
			restarts:           1
			steps_per_run:      1
			min_accepted_steps: 1
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           0
			steps_per_run:      1
			min_accepted_steps: 1
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      0
			min_accepted_steps: 1
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      max_int
			min_accepted_steps: 1
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      2
			min_accepted_steps: 0
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      2
			min_accepted_steps: 3
			shrink_policy:      .disabled
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      2
			min_accepted_steps: 1
			shrink_policy:      .unset
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      2
			min_accepted_steps: 1
			shrink_policy:      .disabled
			shrink_match:       .any_fail
		},
		ModelConfig{
			seed:               s
			restarts:           1
			steps_per_run:      2
			min_accepted_steps: 1
			shrink_policy:      .disabled
			max_shrink_steps:   1
		},
		ModelConfig{
			seed:                s
			restarts:            1
			steps_per_run:       2
			min_accepted_steps:  1
			shrink_policy:       .disabled
			max_shrink_attempts: 1
		},
		ModelConfig{
			seed:                s
			restarts:            1
			steps_per_run:       2
			min_accepted_steps:  1
			shrink_policy:       .enabled
			shrink_match:        .unset
			max_shrink_steps:    1
			max_shrink_attempts: 1
		},
		ModelConfig{
			seed:                s
			restarts:            1
			steps_per_run:       2
			min_accepted_steps:  1
			shrink_policy:       .enabled
			shrink_match:        .any_fail
			max_shrink_steps:    0
			max_shrink_attempts: 1
		},
		ModelConfig{
			seed:                s
			restarts:            1
			steps_per_run:       2
			min_accepted_steps:  1
			shrink_policy:       .enabled
			shrink_match:        .any_fail
			max_shrink_steps:    2
			max_shrink_attempts: 1
		},
	]!
	for bcfg in bad_mcfgs {
		if _ := run_model[HeapModel, HeapSut, u8](bcfg, heap_model_init, heap_model_gen,
			heap_model_step, heap_model_destroy, &tr)
		{
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
	}
	if _ := run_model[HeapModel, HeapSut, u8](ModelConfig{
		seed:               s
		restarts:           1
		steps_per_run:      1
		min_accepted_steps: 1
		shrink_policy:      .disabled
	}, unsafe { nil }, heap_model_gen, heap_model_step, heap_model_destroy, &tr)
	{
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	assert tr.allocs == tr.frees

	// Heap-backed M/S with shrink replay
	mut rep := run_model[HeapModel, HeapSut, u8](ModelConfig{
		seed:                s
		restarts:            5
		steps_per_run:       12
		min_accepted_steps:  1
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    16
		max_shrink_attempts: 32
	}, heap_model_init, heap_model_gen, heap_model_step, heap_model_destroy, &tr) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep.status == .falsified
	assert rep.shrunk_cmd_len == 2
	assert tr.allocs == tr.frees
	rep.destroy()
}

struct TwoBugModelState {
mut:
	opened bool
}

fn two_bug_init(_ Seed, _ voidptr) !(TwoBugModelState, TwoBugModelState) {
	return TwoBugModelState{}, TwoBugModelState{}
}

fn two_bug_gen(mut _ random.Rng, _ &TwoBugModelState, step int, _ voidptr) !u8 {
	if step == 0 {
		return u8(0) // open
	}
	if step == 1 {
		return u8(2) // noop
	}
	return u8(1) // write
}

fn two_bug_step(mut m TwoBugModelState, mut s TwoBugModelState, cmd u8, _ voidptr) StepResult {
	if cmd == 0 {
		m.opened = true
		s.opened = true
		return StepResult{
			outcome: .accepted
		}
	}
	if cmd == 2 {
		return StepResult{
			outcome: .accepted
		}
	}
	if !s.opened {
		return StepResult{
			outcome:      .mismatch
			failure_code: 200
		}
	}
	return StepResult{
		outcome:      .mismatch
		failure_code: 100
	}
}

fn two_bug_destroy(mut _ TwoBugModelState, mut _ TwoBugModelState, _ voidptr) {}

fn test_run_model_same_failure_code_preserves_original_mismatch() {
	seed := new_seed(17, 3, .xoshiro256ss_v1) or { panic('seed') }

	mut rep_same := run_model[TwoBugModelState, TwoBugModelState, u8](ModelConfig{
		seed:                seed
		restarts:            1
		steps_per_run:       3
		min_accepted_steps:  1
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    16
		max_shrink_attempts: 64
	}, two_bug_init, two_bug_gen, two_bug_step, two_bug_destroy, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_same.destroy()
	}
	assert rep_same.status == .falsified
	assert rep_same.failure_code == 100
	assert rep_same.shrunk_cmd_len == 2
	assert rep_same.failing_commands[0] == u8(0)
	assert rep_same.failing_commands[1] == u8(1)

	mut rep_any := run_model[TwoBugModelState, TwoBugModelState, u8](ModelConfig{
		seed:                seed
		restarts:            1
		steps_per_run:       3
		min_accepted_steps:  1
		shrink_policy:       .enabled
		shrink_match:        .any_fail
		max_shrink_steps:    16
		max_shrink_attempts: 64
	}, two_bug_init, two_bug_gen, two_bug_step, two_bug_destroy, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_any.destroy()
	}
	assert rep_any.status == .falsified
	assert rep_any.shrunk_cmd_len == 1
	assert rep_any.failing_commands[0] == u8(1)
}
