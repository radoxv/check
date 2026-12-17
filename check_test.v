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
	assert version == '0.3.0'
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

enum TriSym {
	x
	y
	z
}

struct PodSym {
	tag u8
	id  u16
}

fn ex_seq_pass_u8(_ []u8, ud voidptr) Verdict {
	if ud != unsafe { nil } {
		mut cnt := unsafe { &int(ud) }
		unsafe {
			*cnt += 1
		}
	}
	return verdict_pass()
}

fn ex_seq_unset_u8(_ []u8, _ voidptr) Verdict {
	return Verdict{}
}

fn ex_seq_discard_all_u8(_ []u8, _ voidptr) Verdict {
	return verdict_discard()
}

fn ex_seq_fail_empty_u8(seq []u8, _ voidptr) Verdict {
	if seq.len == 0 {
		return verdict_fail(710)
	}
	return verdict_pass()
}

fn ex_seq_discard_even_len_u8(seq []u8, _ voidptr) Verdict {
	if seq.len % 2 == 0 {
		return verdict_discard()
	}
	return verdict_pass()
}

fn ex_seq_fail_pod(seq []PodSym, _ voidptr) Verdict {
	if seq.len == 2 && seq[0].id == 20 && seq[1].id == 10 {
		return verdict_fail(711)
	}
	return verdict_pass()
}

fn ex_seq_fail_tri(seq []TriSym, _ voidptr) Verdict {
	if seq.len == 2 && seq[0] == .z && seq[1] == .x {
		return verdict_fail(712)
	}
	return verdict_pass()
}

fn ex_pair_pass_u32(_ []u32, _ []u32, ud voidptr) Verdict {
	if ud != unsafe { nil } {
		mut cnt := unsafe { &int(ud) }
		unsafe {
			*cnt += 1
		}
	}
	return verdict_pass()
}

fn ex_pair_unset_u32(_ []u32, _ []u32, _ voidptr) Verdict {
	return Verdict{}
}

fn ex_pair_discard_all_u32(_ []u32, _ []u32, _ voidptr) Verdict {
	return verdict_discard()
}

fn ex_pair_fail_empty_u32(a []u32, b []u32, _ voidptr) Verdict {
	if a.len == 0 && b.len == 0 {
		return verdict_fail(720)
	}
	return verdict_pass()
}

fn ex_chunk_pass_u8(_ []u8, _ []int, ud voidptr) Verdict {
	if ud != unsafe { nil } {
		mut cnt := unsafe { &int(ud) }
		unsafe {
			*cnt += 1
		}
	}
	return verdict_pass()
}

fn ex_chunk_unset_u8(_ []u8, _ []int, _ voidptr) Verdict {
	return Verdict{}
}

fn ex_chunk_discard_all_u8(_ []u8, _ []int, _ voidptr) Verdict {
	return verdict_discard()
}

fn ex_chunk_fail_zero_cuts_u8(_ []u8, cuts []int, _ voidptr) Verdict {
	if cuts.len == 0 {
		return verdict_fail(730)
	}
	return verdict_pass()
}

fn test_exhaustive_config_validation_and_counts() {
	// Zero-value configs fail closed.
	if _ := (ExhaustiveSeqConfig{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (ExhaustivePairConfig{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (ExhaustiveChunkSplitConfig{}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// Unset policies, zero max_cases, and inverted bounds.
	if _ := (ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     0
		budget_policy: .require_complete
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (ExhaustiveSeqConfig{
		min_len:       3
		max_len:       2
		max_cases:     10
		budget_policy: .require_complete
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	if _ := (ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     1
		min_len_b:     0
		max_len_b:     1
		max_cases:     10
		budget_policy: .require_complete
		order:         .unset
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     1
		min_len_b:     2
		max_len_b:     1
		max_cases:     10
		budget_policy: .require_complete
		order:         .by_total_len
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	if _ := (ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     10
		budget_policy: .require_complete
		split_policy:  .unset
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := (ExhaustiveChunkSplitConfig{
		min_cuts:      -1
		max_cuts:      2
		max_cases:     10
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	if _ := (ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      max_exhaustive_cuts + 1
		max_cases:     10
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}).validate() {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	// count_exhaustive_seqs exact boundaries and overflow guards.
	if _ := count_exhaustive_seqs(0, 0, 1) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	if _ := count_exhaustive_seqs(max_exhaustive_alphabet_len + 1, 0, 1) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	if _ := count_exhaustive_seqs(2, 3, 2) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	assert (count_exhaustive_seqs(1, 0, 0) or { panic('1^0') }) == u64(1)
	assert (count_exhaustive_seqs(1, 63, 65) or { panic('1^63..65') }) == u64(3)
	assert (count_exhaustive_seqs(1, 0, max_int) or { panic('1^0..max_int') }) == u64(max_int) +
		u64(1)
	assert (count_exhaustive_seqs(2, 0, 3) or { panic('2^0..3') }) == u64(15)
	assert (count_exhaustive_seqs(2, 0, 63) or { panic('2^0..63') }) == max_u64
	assert (count_exhaustive_seqs(2, 63, 63) or { panic('2^63') }) == (u64(1) << 63)
	if _ := count_exhaustive_seqs(2, 0, 64) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	if _ := count_exhaustive_seqs(2, 64, 64) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert (count_exhaustive_seqs(3, 0, 4) or { panic('3^0..4') }) == u64(121)
	assert (count_exhaustive_seqs(3, 0, 40) or { panic('3^0..40') }) == u64(18236498188585393201)
	if _ := count_exhaustive_seqs(3, 0, 41) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	if _ := count_exhaustive_seqs(256, 8, 8) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	// count_exhaustive_pairs exact boundaries, range precedence, and product overflow.
	assert (count_exhaustive_pairs(2, 0, 3, 0, 3) or { panic('pairs 15*15') }) == u64(225)
	assert (count_exhaustive_pairs(2, 0, 63, 0, 0) or { panic('pairs max_u64*1') }) == max_u64
	if _ := count_exhaustive_pairs(2, 0, 63, 0, 1) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	if _ := count_exhaustive_pairs(2, 0, 64, 5, 2) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}

	// count_exhaustive_chunk_splits exact boundaries and binomial overflow.
	if _ := count_exhaustive_chunk_splits(4, 0, 1, .unset) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := count_exhaustive_chunk_splits(-1, 0, 1, .non_empty_chunks) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	if _ := count_exhaustive_chunk_splits(0, 1, 2, .non_empty_chunks) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	if _ := count_exhaustive_chunk_splits(1, 1, 2, .non_empty_chunks) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	assert (count_exhaustive_chunk_splits(0, 0, 2, .non_empty_chunks) or { panic('empty 0..2') }) == u64(1)
	assert (count_exhaustive_chunk_splits(5, 0, 2, .non_empty_chunks) or { panic('5 0..2') }) == u64(11)
	assert (count_exhaustive_chunk_splits(5, 0, 100, .non_empty_chunks) or { panic('5 0..100') }) == u64(16)
	assert (count_exhaustive_chunk_splits(67, 33, 33, .non_empty_chunks) or { panic('C(66,33)') }) == u64(7219428434016265740)
	if _ := count_exhaustive_chunk_splits(69, 34, 34, .non_empty_chunks) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert (count_exhaustive_chunk_splits(0, 0, 3, .allow_empty_chunks) or { panic('empty allow') }) == u64(4)
	assert (count_exhaustive_chunk_splits(2, 0, 2, .allow_empty_chunks) or { panic('2 allow') }) == u64(10)
	if _ := count_exhaustive_chunk_splits(35, 34, 34, .allow_empty_chunks) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
}

fn test_exhaustive_duplicates_nil_unset_and_atomicity() {
	seq_cfg := ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}
	pair_cfg := ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     2
		max_cases:     64
		budget_policy: .require_complete
		order:         .by_total_len
	}
	chunk_cfg := ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     16
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}

	// Empty alphabet rejected.
	empty_u8 := []u8{}
	if _ := run_exhaustive_seq[u8](seq_cfg, empty_u8, ex_seq_pass_u8, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}
	empty_u32 := []u32{}
	if _ := run_exhaustive_pairs[u32](pair_cfg, empty_u32, ex_pair_pass_u32, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_empty_domain)
	}

	// Duplicate symbols rejected (u8, u32, POD struct, and non-reflexive f64 NaN).
	dup_u8 := [u8(`a`), u8(`b`), u8(`a`)]
	dup_u32 := [u32(7), u32(9), u32(9)]
	dup_pod := [PodSym{
		tag: 1
		id:  10
	}, PodSym{
		tag: 1
		id:  10
	}]
	nan_alpha := [0.0, math.nan()]
	ab_u8 := [u8(`a`), u8(`b`)]
	ab_u32 := [u32(1), u32(2)]
	data5 := [u8(`a`), u8(`b`), u8(`c`), u8(`d`), u8(`e`)]
	defer {
		unsafe {
			dup_u8.free()
			dup_u32.free()
			dup_pod.free()
			nan_alpha.free()
			ab_u8.free()
			ab_u32.free()
			data5.free()
		}
	}
	if _ := run_exhaustive_seq[u8](seq_cfg, dup_u8, ex_seq_pass_u8, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	if _ := run_exhaustive_pairs[u32](pair_cfg, dup_u32, ex_pair_pass_u32, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	if _ := run_exhaustive_seq[PodSym](seq_cfg, dup_pod, ex_seq_fail_pod, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	mut nan_out := []f64{len: 2, init: 9.0}
	defer {
		unsafe { nan_out.free() }
	}
	if _ := decode_exhaustive_seq_into[f64](seq_cfg, nan_alpha, 0, mut nan_out) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	assert nan_out[0] == 9.0 && nan_out[1] == 9.0

	// Nil callbacks rejected.
	if _ := run_exhaustive_seq[u8](seq_cfg, ab_u8, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := run_exhaustive_pairs[u32](pair_cfg, ab_u32, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if _ := run_exhaustive_chunk_splits[u8](chunk_cfg, ab_u8, unsafe { nil }, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}

	// .require_complete rejects before invoking callback even once.
	mut calls := 0
	if _ := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       3
		max_cases:     14
		budget_policy: .require_complete
	}, ab_u8, ex_seq_pass_u8, &calls) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert calls == 0

	if _ := run_exhaustive_pairs[u32](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     2
		max_cases:     48
		budget_policy: .require_complete
		order:         .by_total_len
	}, ab_u32, ex_pair_pass_u32, &calls) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert calls == 0

	if _ := run_exhaustive_chunk_splits[u8](ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     10
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}, data5, ex_chunk_pass_u8, &calls) {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	assert calls == 0

	// Unset verdict fails closed with err_invalid_verdict (0 leaks under LSan).
	if _ := run_exhaustive_seq[u8](seq_cfg, ab_u8, ex_seq_unset_u8, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}
	if _ := run_exhaustive_pairs[u32](pair_cfg, ab_u32, ex_pair_unset_u32, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}
	if _ := run_exhaustive_chunk_splits[u8](chunk_cfg, data5, ex_chunk_unset_u8, unsafe { nil }) {
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}

	// Decode error atomicity: sentinel buffers must remain untouched on error.
	mut seq_tiny := []u8{len: 1, init: u8(0xa5)}
	defer {
		unsafe { seq_tiny.free() }
	}
	if _ := decode_exhaustive_seq_into[u8](seq_cfg, ab_u8, 3, mut seq_tiny) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	assert seq_tiny[0] == u8(0xa5)
	if _ := decode_exhaustive_seq_into[u8](seq_cfg, ab_u8, 7, mut seq_tiny) {
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	assert seq_tiny[0] == u8(0xa5)

	mut pa_ok := []u32{len: 2, init: u32(0xdead)}
	mut pb_tiny := []u32{len: 1, init: u32(0xbeef)}
	defer {
		unsafe {
			pa_ok.free()
			pb_tiny.free()
		}
	}
	// Index 5 in by_total_len for 0..2 x 0..2 is ("", [1,1]) -> len_a=0, len_b=2 -> pb_tiny too small.
	if _ := decode_exhaustive_pair_into[u32](pair_cfg, ab_u32, 5, mut pa_ok, mut pb_tiny) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	assert pa_ok[0] == u32(0xdead) && pa_ok[1] == u32(0xdead) && pb_tiny[0] == u32(0xbeef)

	mut cuts_tiny := []int{len: 1, init: -99}
	defer {
		unsafe { cuts_tiny.free() }
	}
	// Index 5 for input_len=5, 0..2 non-empty is first 2-cut split [1, 2].
	if _ := decode_exhaustive_chunk_split_into(chunk_cfg, 5, 5, mut cuts_tiny) {
		assert false
	} else {
		expect_err_code(err, err_buffer_too_small)
	}
	assert cuts_tiny[0] == -99
}

fn test_exhaustive_statuses_generics_and_idempotent_destroy() {
	ab_u8 := [u8(`a`), u8(`b`)]
	ab_u32 := [u32(10), u32(20)]
	data5 := [u8(`a`), u8(`b`), u8(`c`), u8(`d`), u8(`e`)]
	pods := [PodSym{
		tag: 1
		id:  10
	}, PodSym{
		tag: 2
		id:  20
	}]
	tris := [TriSym.x, .y, .z]
	defer {
		unsafe {
			ab_u8.free()
			ab_u32.free()
			data5.free()
			pods.free()
			tris.free()
		}
	}

	// Empty counterexample (len 0) preserves has_counterexample until destroy().
	mut rep_empty := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     10
		budget_policy: .require_complete
	}, ab_u8, ex_seq_fail_empty_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_empty.status == .falsified && !rep_empty.passed
	assert rep_empty.has_counterexample && rep_empty.counterexample.len == 0
	assert rep_empty.failing_case_index == 0 && rep_empty.cases_run == 1 && rep_empty.failure_code == 710
	rep_empty.destroy()
	assert !rep_empty.has_counterexample
	rep_empty.destroy()

	mut rep_pair_empty := run_exhaustive_pairs[u32](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     1
		min_len_b:     0
		max_len_b:     1
		max_cases:     16
		budget_policy: .require_complete
		order:         .by_first_then_second
	}, ab_u32, ex_pair_fail_empty_u32, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_pair_empty.status == .falsified && rep_pair_empty.has_counterexample
	assert rep_pair_empty.counterexample_a.len == 0 && rep_pair_empty.counterexample_b.len == 0
	assert rep_pair_empty.failure_code == 720
	rep_pair_empty.destroy()
	assert !rep_pair_empty.has_counterexample
	rep_pair_empty.destroy()

	mut rep_chunk_zero := run_exhaustive_chunk_splits[u8](ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     16
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}, data5, ex_chunk_fail_zero_cuts_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_chunk_zero.status == .falsified && rep_chunk_zero.has_counterexample
	assert rep_chunk_zero.failing_cuts.len == 0 && rep_chunk_zero.failure_code == 730
	rep_chunk_zero.destroy()
	assert !rep_chunk_zero.has_counterexample
	rep_chunk_zero.destroy()

	// .all_discarded prevents vacuous pass across all three combinators.
	mut rep_all_d := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}, ab_u8, ex_seq_discard_all_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_all_d.destroy()
	}
	assert rep_all_d.status == .all_discarded && !rep_all_d.passed && rep_all_d.discards == 7

	mut rep_pair_d := run_exhaustive_pairs[u32](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     1
		min_len_b:     0
		max_len_b:     1
		max_cases:     16
		budget_policy: .require_complete
		order:         .by_total_len
	}, ab_u32, ex_pair_discard_all_u32, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_pair_d.destroy()
	}
	assert rep_pair_d.status == .all_discarded && !rep_pair_d.passed && rep_pair_d.discards == 9

	mut rep_chunk_d := run_exhaustive_chunk_splits[u8](ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     16
		budget_policy: .require_complete
		split_policy:  .non_empty_chunks
	}, data5, ex_chunk_discard_all_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_chunk_d.destroy()
	}
	assert rep_chunk_d.status == .all_discarded && !rep_chunk_d.passed && rep_chunk_d.discards == 11

	// Partial discards + passes still pass honestly with exact discard count.
	mut rep_partial := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}, ab_u8, ex_seq_discard_even_len_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_partial.destroy()
	}
	assert rep_partial.status == .passed && rep_partial.passed && rep_partial.cases_run == 7
		&& rep_partial.discards == 5

	// .stop_at_budget returns .budget_exhausted with exact cases_run.
	mut rep_bud_s := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       4
		max_cases:     10
		budget_policy: .stop_at_budget
	}, ab_u8, ex_seq_pass_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_bud_s.destroy()
	}
	assert rep_bud_s.status == .budget_exhausted && !rep_bud_s.passed
		&& rep_bud_s.total_cases == 31 && rep_bud_s.cases_run == 10

	mut rep_bud_p := run_exhaustive_pairs[u32](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     2
		min_len_b:     0
		max_len_b:     2
		max_cases:     12
		budget_policy: .stop_at_budget
		order:         .by_total_len
	}, ab_u32, ex_pair_pass_u32, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_bud_p.destroy()
	}
	assert rep_bud_p.status == .budget_exhausted && !rep_bud_p.passed
		&& rep_bud_p.total_cases == 49 && rep_bud_p.cases_run == 12

	mut rep_bud_c := run_exhaustive_chunk_splits[u8](ExhaustiveChunkSplitConfig{
		min_cuts:      0
		max_cuts:      2
		max_cases:     4
		budget_policy: .stop_at_budget
		split_policy:  .non_empty_chunks
	}, data5, ex_chunk_pass_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_bud_c.destroy()
	}
	assert rep_bud_c.status == .budget_exhausted && !rep_bud_c.passed
		&& rep_bud_c.total_cases == 11 && rep_bud_c.cases_run == 4

	// Generic POD struct and enum alphabets.
	mut rep_pod := run_exhaustive_seq[PodSym](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}, pods, ex_seq_fail_pod, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_pod.destroy()
	}
	assert rep_pod.status == .falsified && rep_pod.failing_case_index == 5
		&& rep_pod.counterexample.len == 2 && rep_pod.counterexample[0].id == 20
		&& rep_pod.counterexample[1].id == 10

	mut rep_tri := run_exhaustive_seq[TriSym](ExhaustiveSeqConfig{
		min_len:       1
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}, tris, ex_seq_fail_tri, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_tri.destroy()
	}
	assert rep_tri.status == .falsified && rep_tri.failing_case_index == 9
		&& rep_tri.counterexample[0] == .z && rep_tri.counterexample[1] == .x

	// Zero-value reports are safe to destroy idempotently.
	mut zs := ExhaustiveSeqReport[u8]{}
	zs.destroy()
	mut zp := ExhaustivePairReport[u8]{}
	zp.destroy()
	mut zc := ExhaustiveChunkSplitReport{}
	zc.destroy()
}

fn test_exhaustive_seq_len_cap_overlap_and_fast_chunk_decode() {
	// max_len > max_exhaustive_seq_len (including V's max_i32 sentinel and max_int) fails closed.
	bad_lens := [max_exhaustive_seq_len + 1, max_i32, max_int]!
	for bl in bad_lens {
		if _ := (ExhaustiveSeqConfig{
			min_len:       0
			max_len:       bl
			max_cases:     1
			budget_policy: .stop_at_budget
		}).validate() {
			assert false
		} else {
			expect_err_code(err, err_limit_exceeded)
		}
		if _ := (ExhaustivePairConfig{
			min_len_a:     0
			max_len_a:     bl
			min_len_b:     0
			max_len_b:     1
			max_cases:     1
			budget_policy: .stop_at_budget
			order:         .by_total_len
		}).validate() {
			assert false
		} else {
			expect_err_code(err, err_limit_exceeded)
		}
		if _ := (ExhaustivePairConfig{
			min_len_a:     0
			max_len_a:     1
			min_len_b:     0
			max_len_b:     bl
			max_cases:     1
			budget_policy: .stop_at_budget
			order:         .by_first_then_second
		}).validate() {
			assert false
		} else {
			expect_err_code(err, err_limit_exceeded)
		}
	}

	// Unary alphabet with max_len == max_exhaustive_seq_len and max_cases == 1 only visits len 0.
	u1 := [u8(`x`)]
	defer {
		unsafe { u1.free() }
	}
	mut rep_u1 := run_exhaustive_seq[u8](ExhaustiveSeqConfig{
		min_len:       0
		max_len:       max_exhaustive_seq_len
		max_cases:     1
		budget_policy: .stop_at_budget
	}, u1, ex_seq_pass_u8, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_u1.status == .budget_exhausted && rep_u1.cases_run == 1
		&& rep_u1.total_cases == u64(max_exhaustive_seq_len) + 1
	rep_u1.destroy()

	mut rep_p1 := run_exhaustive_pairs[u8](ExhaustivePairConfig{
		min_len_a:     0
		max_len_a:     max_exhaustive_seq_len
		min_len_b:     0
		max_len_b:     max_exhaustive_seq_len
		max_cases:     1
		budget_policy: .stop_at_budget
		order:         .by_total_len
	}, u1, fn (_ []u8, _ []u8, _ voidptr) Verdict {
		return verdict_pass()
	}, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rep_p1.status == .budget_exhausted && rep_p1.cases_run == 1
	rep_p1.destroy()

	// Overlapping alphabet/out and out_a/out_b fail closed atomically without corrupting bytes.
	mut shared_buf := [u8(`a`), u8(`b`), u8(`c`)]
	defer {
		unsafe { shared_buf.free() }
	}
	seq_cfg := ExhaustiveSeqConfig{
		min_len:       0
		max_len:       2
		max_cases:     16
		budget_policy: .require_complete
	}
	mut alias_out := unsafe { shared_buf[..2] }
	alpha_view := unsafe { shared_buf[..2] }
	if _ := decode_exhaustive_seq_into[u8](seq_cfg, alpha_view, 5, mut alias_out) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	assert shared_buf[0] == u8(`a`) && shared_buf[1] == u8(`b`) && shared_buf[2] == u8(`c`)

	pair_cfg := ExhaustivePairConfig{
		min_len_a:     1
		max_len_a:     2
		min_len_b:     1
		max_len_b:     2
		max_cases:     64
		budget_policy: .require_complete
		order:         .by_total_len
	}
	mut pair_alias := []u8{len: 3, init: u8(0x77)}
	defer {
		unsafe { pair_alias.free() }
	}
	mut pa_view := unsafe { pair_alias[..2] }
	mut pb_view := unsafe { pair_alias[1..3] }
	// Under .by_total_len for 1..2 x 1..2: total=2 has 4 pairs (0..3); total=3 len_a=1,len_b=2 has 8 (4..11);
	// total=3 len_a=2,len_b=1 starts at index 12 -> out_a=[0..2) overlaps out_b=[1..2) at byte 1!
	if _ := decode_exhaustive_pair_into[u8](pair_cfg, alpha_view, 12, mut pa_view, mut pb_view) {
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	assert pair_alias[0] == u8(0x77) && pair_alias[1] == u8(0x77) && pair_alias[2] == u8(0x77)

	// Fast O(1) / O(log N) chunk-split decode on huge input_len (would hang if linear).
	mut big_cuts := []int{len: 2}
	defer {
		unsafe { big_cuts.free() }
	}
	big_one_cfg := ExhaustiveChunkSplitConfig{
		min_cuts:      1
		max_cuts:      1
		max_cases:     1
		budget_policy: .stop_at_budget
		split_policy:  .allow_empty_chunks
	}
	k1 := decode_exhaustive_chunk_split_into(big_one_cfg, max_int, u64(max_int), mut big_cuts) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert k1 == 1 && big_cuts[0] == max_int

	// 2 non-empty cuts on N = 100_000_000: last case is [99_999_998, 99_999_999].
	big_two_cfg := ExhaustiveChunkSplitConfig{
		min_cuts:      2
		max_cuts:      2
		max_cases:     1
		budget_policy: .stop_at_budget
		split_policy:  .non_empty_chunks
	}
	tot_big2 := count_exhaustive_chunk_splits(100_000_000, 2, 2, .non_empty_chunks) or {
		errors.destroy_error(err)
		assert false
		return
	}
	k2 := decode_exhaustive_chunk_split_into(big_two_cfg, 100_000_000, tot_big2 - 1, mut big_cuts) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert k2 == 2 && big_cuts[0] == 99_999_998 && big_cuts[1] == 99_999_999
}

// --- AC-72 Zeller ddmin unit tests ---

fn ddmin_pass_bytes(_ []u8, _ voidptr) Verdict {
	return verdict_pass()
}

fn ddmin_unset_bytes(_ []u8, _ voidptr) Verdict {
	return Verdict{}
}

fn ddmin_unset_on_short_bytes(cand []u8, _ voidptr) Verdict {
	if cand.len <= 1 {
		return Verdict{}
	}
	return verdict_fail(501)
}

fn ddmin_empty_fails_bytes(_ []u8, _ voidptr) Verdict {
	return verdict_fail(502)
}

fn ddmin_two_codes_bytes(cand []u8, _ voidptr) Verdict {
	mut has_aa := false
	for i := 0; i + 1 < cand.len; i++ {
		if cand[i] == u8(`A`) && cand[i + 1] == u8(`A`) {
			has_aa = true
			break
		}
	}
	if !has_aa {
		return verdict_pass()
	}
	if cand.len >= 6 {
		return verdict_fail(100)
	}
	return verdict_fail(200)
}

fn ddmin_pass_indices(_ []int, _ voidptr) Verdict {
	return verdict_pass()
}

fn ddmin_unset_indices(_ []int, _ voidptr) Verdict {
	return Verdict{}
}

fn ddmin_indices_need_pair(indices []int, _ voidptr) Verdict {
	mut has3 := false
	mut has11 := false
	for idx in indices {
		if idx == 3 {
			has3 = true
		} else if idx == 11 {
			has11 = true
		}
	}
	if has3 && has11 {
		return verdict_fail(611)
	}
	return verdict_pass()
}

fn test_ddmin_config_validation_and_fail_closed() {
	bad_cfgs := [
		DdminConfig{
			max_evals:    0
			max_steps:    4
			match_policy: .any_fail
			dedup_policy: .disabled
		},
		DdminConfig{
			max_evals:    4
			max_steps:    0
			match_policy: .any_fail
			dedup_policy: .disabled
		},
		DdminConfig{
			max_evals:    4
			max_steps:    4
			match_policy: .unset
			dedup_policy: .disabled
		},
		DdminConfig{
			max_evals:    4
			max_steps:    4
			match_policy: .any_fail
			dedup_policy: .unset
		},
		DdminConfig{
			max_evals:         4
			max_steps:         4
			match_policy:      .any_fail
			dedup_policy:      .disabled
			max_cache_entries: 1
		},
		DdminConfig{
			max_evals:       4
			max_steps:       4
			match_policy:    .any_fail
			dedup_policy:    .disabled
			max_cache_bytes: 16
		},
		DdminConfig{
			max_evals:         4
			max_steps:         4
			match_policy:      .any_fail
			dedup_policy:      .exact_bounded
			max_cache_entries: 0
			max_cache_bytes:   64
		},
		DdminConfig{
			max_evals:         4
			max_steps:         4
			match_policy:      .any_fail
			dedup_policy:      .exact_bounded
			max_cache_entries: 16
			max_cache_bytes:   0
		},
	]!
	for bcfg in bad_cfgs {
		if _ := bcfg.validate() {
			assert false
		} else {
			expect_err_code(err, err_invalid_config)
		}
	}
	over_cfg := DdminConfig{
		max_evals:         4
		max_steps:         4
		match_policy:      .any_fail
		dedup_policy:      .exact_bounded
		max_cache_entries: max_ddmin_cache_entries + 1
		max_cache_bytes:   64
	}
	if _ := over_cfg.validate() {
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}

	ok_cfg := DdminConfig{
		max_evals:    64
		max_steps:    64
		match_policy: .same_failure_code
		dedup_policy: .disabled
	}
	mut sample := []u8{len: 4, init: u8(`x`)}
	defer {
		unsafe { sample.free() }
	}
	// Nil predicate
	if mut r := ddmin_bytes(sample, ok_cfg, unsafe { nil }, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	if mut r := ddmin_indices(4, ok_cfg, unsafe { nil }, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_config)
	}
	// Negative / oversized item_count
	if mut r := ddmin_indices(-1, ok_cfg, ddmin_pass_indices, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_range)
	}
	if mut r := ddmin_indices(max_ddmin_input_len + 1, ok_cfg, ddmin_pass_indices, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_limit_exceeded)
	}
	// Baseline does not fail -> err_invalid_input
	if mut r := ddmin_bytes(sample, ok_cfg, ddmin_pass_bytes, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	if mut r := ddmin_indices(4, ok_cfg, ddmin_pass_indices, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_input)
	}
	// Unset verdict on baseline and mid-run -> err_invalid_verdict (0 leaks)
	if mut r := ddmin_bytes(sample, ok_cfg, ddmin_unset_bytes, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}
	if mut r := ddmin_bytes(sample, ok_cfg, ddmin_unset_on_short_bytes, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}
	if mut r := ddmin_indices(4, ok_cfg, ddmin_unset_indices, unsafe { nil }) {
		r.destroy()
		assert false
	} else {
		expect_err_code(err, err_invalid_verdict)
	}

	// Empty input failing baseline is immediately 1-minimal in 1 eval.
	mut rempty := ddmin_bytes([]u8{}, ok_cfg, ddmin_empty_fails_bytes, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rempty.status == .minimized_one_minimal
	assert rempty.is_one_minimal && !rempty.budget_exhausted
	assert rempty.evals_run == 1 && rempty.minimized_len == 0 && rempty.failure_code == 502
	rempty.destroy()
	rempty.destroy()

	// Non-empty input where empty fails shrinks in 2 evals (baseline + empty).
	mut rempty2 := ddmin_bytes(sample, ok_cfg, ddmin_empty_fails_bytes, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert rempty2.status == .minimized_one_minimal
	assert rempty2.is_one_minimal && rempty2.minimized_len == 0 && rempty2.evals_run == 2
	assert rempty2.steps_succeeded == 1
	rempty2.destroy()
	rempty2.destroy()
}

fn test_ddmin_bytes_and_indices_match_policies_and_budget() {
	mut inp := []u8{len: 10, init: u8(`z`)}
	inp[3] = u8(`A`)
	inp[4] = u8(`A`)
	defer {
		unsafe { inp.free() }
	}
	// same_failure_code preserves code 100 (requires len >= 6).
	mut r_same := ddmin_bytes(inp, DdminConfig{
		max_evals:         256
		max_steps:         64
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 128
		max_cache_bytes:   4096
	}, ddmin_two_codes_bytes, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_same.status == .minimized_one_minimal && r_same.is_one_minimal
	assert r_same.minimized_len == 6 && r_same.failure_code == 100
	assert ddmin_two_codes_bytes(r_same.witness, unsafe { nil }).failure_code == 100
	r_same.destroy()
	r_same.destroy()

	// any_fail shrinks all the way to "AA" (len 2, code 200).
	mut r_any := ddmin_bytes(inp, DdminConfig{
		max_evals:         256
		max_steps:         64
		match_policy:      .any_fail
		dedup_policy:      .exact_bounded
		max_cache_entries: 128
		max_cache_bytes:   4096
	}, ddmin_two_codes_bytes, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_any.status == .minimized_one_minimal && r_any.is_one_minimal
	assert r_any.minimized_len == 2 && r_any.failure_code == 200
	assert r_any.witness[0] == u8(`A`) && r_any.witness[1] == u8(`A`)
	r_any.destroy()

	// Tight max_evals = 1 returns honest .budget_exhausted and never exceeds max_evals.
	mut r_bud1 := ddmin_bytes(inp, DdminConfig{
		max_evals:    1
		max_steps:    64
		match_policy: .any_fail
		dedup_policy: .disabled
	}, ddmin_two_codes_bytes, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_bud1.status == .budget_exhausted && !r_bud1.is_one_minimal && r_bud1.budget_exhausted
	assert r_bud1.evals_run == 1 && r_bud1.minimized_len == 10
	r_bud1.destroy()

	// Tight max_steps = 1 stops after 1 shrink step with honest .budget_exhausted.
	mut r_st1 := ddmin_indices(16, DdminConfig{
		max_evals:         256
		max_steps:         1
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 64
		max_cache_bytes:   4096
	}, ddmin_indices_need_pair, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_st1.status == .budget_exhausted && !r_st1.is_one_minimal && r_st1.budget_exhausted
	assert r_st1.steps_succeeded == 1 && r_st1.minimized_len < 16
	assert ddmin_indices_need_pair(r_st1.witness, unsafe { nil }).status == .fail
	r_st1.destroy()

	// Unconstrained ddmin_indices finds exact 1-minimal witness [3, 11].
	mut r_idx := ddmin_indices(16, DdminConfig{
		max_evals:         256
		max_steps:         64
		match_policy:      .same_failure_code
		dedup_policy:      .exact_bounded
		max_cache_entries: 64
		max_cache_bytes:   4096
	}, ddmin_indices_need_pair, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	assert r_idx.status == .minimized_one_minimal && r_idx.is_one_minimal
	assert r_idx.minimized_len == 2 && r_idx.witness[0] == 3 && r_idx.witness[1] == 11
	assert r_idx.failure_code == 611
	r_idx.destroy()
	r_idx.destroy()
}

fn test_ddmin_exact_cache_forced_hash_collision() {
	mut bcache := new_ddmin_byte_cache(8, 256) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		bcache.destroy()
	}
	mut a := []u8{len: 3}
	a[0] = u8(`a`)
	a[1] = u8(`b`)
	a[2] = u8(`c`)
	mut b := []u8{len: 3}
	b[0] = u8(`x`)
	b[1] = u8(`y`)
	b[2] = u8(`z`)
	defer {
		unsafe {
			a.free()
			b.free()
		}
	}
	forced_hash := u64(0xdeadbeefcafebabe)
	bcache.insert(a, forced_hash, true, 101)
	// Different bytes with identical hash MUST miss (zero hash-collision false hits).
	_, _, hit_b := bcache.lookup(b, forced_hash)
	assert !hit_b
	// Same bytes with same hash MUST hit with exact metadata.
	m_a, c_a, hit_a := bcache.lookup(a, forced_hash)
	assert hit_a && m_a && c_a == 101
	// Insert colliding key and verify both coexist independently.
	bcache.insert(b, forced_hash, false, 0)
	m_a2, c_a2, hit_a2 := bcache.lookup(a, forced_hash)
	m_b2, c_b2, hit_b2 := bcache.lookup(b, forced_hash)
	assert hit_a2 && m_a2 && c_a2 == 101
	assert hit_b2 && !m_b2 && c_b2 == 0

	mut icache := new_ddmin_index_cache(8, 256) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		icache.destroy()
	}
	mut ia := []int{len: 2}
	ia[0] = 1
	ia[1] = 2
	mut ib := []int{len: 2}
	ib[0] = 3
	ib[1] = 4
	defer {
		unsafe {
			ia.free()
			ib.free()
		}
	}
	icache.insert(ia, forced_hash, true, 202)
	_, _, hit_ib := icache.lookup(ib, forced_hash)
	assert !hit_ib
	icache.insert(ib, forced_hash, false, 0)
	mi_a, ci_a, hit_ia := icache.lookup(ia, forced_hash)
	mi_b, ci_b, hit_ib2 := icache.lookup(ib, forced_hash)
	assert hit_ia && mi_a && ci_a == 202
	assert hit_ib2 && !mi_b && ci_b == 0
}

fn gen_const_100(mut _ random.Rng, _ int, _ voidptr) !i64 {
	return i64(100)
}

fn prop_two_failure_codes(v i64, _ voidptr) Verdict {
	if v >= 50 {
		return verdict_fail(100)
	}
	if v >= 10 {
		return verdict_fail(200)
	}
	return verdict_pass()
}

fn test_run_property_and_model_any_fail_updates_failure_code() {
	seed := new_seed(17, 3, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	gen := new_gen[i64](gen_const_100, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	sh := new_shrinker[i64](shrink_i64_zero, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}

	mut rep_same := run_property[i64](PropertyConfig{
		seed:                seed
		cases:               1
		max_discards:        0
		min_size:            0
		max_size:            1
		shrink_policy:       .enabled
		shrink_match:        .same_failure_code
		max_shrink_steps:    64
		max_shrink_attempts: 256
		value_lifetime:      .value_pod
	}, gen, prop_two_failure_codes, sh, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_same.destroy()
	}
	assert rep_same.status == .falsified
	assert rep_same.counterexample == 50
	assert rep_same.failure_code == 100
	assert prop_two_failure_codes(rep_same.counterexample, unsafe { nil }).failure_code == rep_same.failure_code

	mut rep_any := run_property[i64](PropertyConfig{
		seed:                seed
		cases:               1
		max_discards:        0
		min_size:            0
		max_size:            1
		shrink_policy:       .enabled
		shrink_match:        .any_fail
		max_shrink_steps:    64
		max_shrink_attempts: 256
		value_lifetime:      .value_pod
	}, gen, prop_two_failure_codes, sh, unsafe { nil }, unsafe { nil }) or {
		errors.destroy_error(err)
		assert false
		return
	}
	defer {
		rep_any.destroy()
	}
	assert rep_any.status == .falsified
	assert rep_any.counterexample == 10
	assert prop_two_failure_codes(rep_any.counterexample, unsafe { nil }).failure_code == 200
	assert rep_any.failure_code == 200
}

fn test_run_model_any_fail_updates_failure_code() {
	seed := new_seed(17, 3, .xoshiro256ss_v1) or {
		errors.destroy_error(err)
		assert false
		return
	}
	mut mrep_any := run_model[TwoBugModelState, TwoBugModelState, u8](ModelConfig{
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
		mrep_any.destroy()
	}
	assert mrep_any.status == .falsified
	assert mrep_any.shrunk_cmd_len == 1
	assert mrep_any.failing_commands[0] == u8(1)
	assert mrep_any.failure_code == 200
}
