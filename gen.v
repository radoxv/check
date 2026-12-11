module check

import base.errors
import kernels.random
import math
import memory

pub enum EdgePolicy {
	unset
	uniform_only
	edge_weighted
}

pub struct EdgeBias {
pub:
	policy        EdgePolicy
	edge_permille u16 // 0 when uniform_only; 1..500 when edge_weighted
}

// uniform_bias returns an EdgeBias with uniform_only sampling.
pub fn uniform_bias() EdgeBias {
	return EdgeBias{
		policy:        .uniform_only
		edge_permille: 0
	}
}

// edge_weighted_bias returns an EdgeBias with edge_weighted sampling at permille (1..500).
pub fn edge_weighted_bias(permille u16) !EdgeBias {
	if permille < 1 || permille > 500 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'edge_permille must be in 1..500')
	}
	return EdgeBias{
		policy:        .edge_weighted
		edge_permille: permille
	}
}

// validate checks that b has a valid policy and matching edge_permille.
pub fn (b EdgeBias) validate() ! {
	match b.policy {
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unset edge policy')
		}
		.uniform_only {
			if b.edge_permille != 0 {
				return errors.new_literal(err_invalid_config, .invalid_input, 'uniform_only requires edge_permille == 0')
			}
		}
		.edge_weighted {
			if b.edge_permille < 1 || b.edge_permille > 500 {
				return errors.new_literal(err_invalid_config, .invalid_input, 'edge_permille must be in 1..500')
			}
		}
	}
}

pub enum NonFiniteGenPolicy {
	unset
	finite_only
	include_specials
}

pub type SampleFn[T] = fn (mut random.Rng, int, voidptr) !T

pub struct Gen[T] {
	sample_fn   SampleFn[T] = unsafe { nil }
	user_data   voidptr
	initialized bool
}

// new_gen constructs a Gen[T] from a non-nil sample_fn and opaque user_data.
pub fn new_gen[T](sample_fn SampleFn[T], user_data voidptr) !Gen[T] {
	if sample_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'sample_fn must not be nil')
	}
	return Gen[T]{
		sample_fn:   sample_fn
		user_data:   user_data
		initialized: true
	}
}

// is_valid reports whether g is initialized.
pub fn (g Gen[T]) is_valid() bool {
	return g.initialized && g.sample_fn != unsafe { nil }
}

// sample generates a value from seed at size.
pub fn (g Gen[T]) sample(seed Seed, size int) !T {
	if !g.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized generator')
	}
	if size < 0 {
		return errors.new_literal(err_invalid_input, .invalid_input, 'size must be >= 0')
	}
	mut rng := unsafe { &random.Rng(malloc_noscan(int(sizeof(random.Rng)))) }
	defer {
		unsafe { free(rng) }
	}
	r_val := seed.rng()!
	unsafe {
		*rng = r_val
	}
	return g.sample_fn(mut rng, size, g.user_data)
}

// sample_from generates a value from an existing rng at size.
pub fn (g Gen[T]) sample_from(mut rng random.Rng, size int) !T {
	if !g.is_valid() || !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized generator or rng')
	}
	if size < 0 {
		return errors.new_literal(err_invalid_input, .invalid_input, 'size must be >= 0')
	}
	return g.sample_fn(mut rng, size, g.user_data)
}

fn push_unique_i64(mut cands [8]i64, count int, v i64) int {
	for i in 0 .. count {
		if cands[i] == v {
			return count
		}
	}
	cands[count] = v
	return count + 1
}

fn push_unique_u64(mut cands [8]u64, count int, v u64) int {
	for i in 0 .. count {
		if cands[i] == v {
			return count
		}
	}
	cands[count] = v
	return count + 1
}

fn push_unique_f64(mut cands [8]f64, count int, v f64) int {
	for i in 0 .. count {
		if cands[i] == v {
			return count
		}
	}
	cands[count] = v
	return count + 1
}

// sample_i64 samples an i64 in inclusive [low, high] according to bias.
pub fn sample_i64(mut rng random.Rng, low i64, high i64, bias EdgeBias) !i64 {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	bias.validate()!
	if low > high {
		return errors.new_literal(err_invalid_range, .invalid_input, 'low must be <= high')
	}
	if low == high {
		return low
	}
	if bias.policy == .edge_weighted {
		roll := rng.next_u64_bounded(1000)!
		if roll < u64(bias.edge_permille) {
			mut cands := [8]i64{}
			mut count := 0
			count = push_unique_i64(mut cands, count, low)
			count = push_unique_i64(mut cands, count, high)
			if low < high {
				count = push_unique_i64(mut cands, count, low + 1)
			}
			if high > low {
				count = push_unique_i64(mut cands, count, high - 1)
			}
			if low <= 0 && high >= 0 {
				count = push_unique_i64(mut cands, count, 0)
			}
			if low <= 1 && high >= 1 {
				count = push_unique_i64(mut cands, count, 1)
			}
			if low <= -1 && high >= -1 {
				count = push_unique_i64(mut cands, count, -1)
			}
			idx := int(rng.next_u64_bounded(u64(count))!)
			return cands[idx]
		}
	}
	span := u64(high) - u64(low)
	if span == max_u64 {
		raw := rng.next_u64()!
		return i64(u64(low) + raw)
	}
	offset := rng.next_u64_bounded(span + 1)!
	return i64(u64(low) + offset)
}

// sample_u64 samples a u64 in inclusive [low, high] according to bias.
pub fn sample_u64(mut rng random.Rng, low u64, high u64, bias EdgeBias) !u64 {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	bias.validate()!
	if low > high {
		return errors.new_literal(err_invalid_range, .invalid_input, 'low must be <= high')
	}
	if low == high {
		return low
	}
	if bias.policy == .edge_weighted {
		roll := rng.next_u64_bounded(1000)!
		if roll < u64(bias.edge_permille) {
			mut cands := [8]u64{}
			mut count := 0
			count = push_unique_u64(mut cands, count, low)
			count = push_unique_u64(mut cands, count, high)
			if low < high {
				count = push_unique_u64(mut cands, count, low + 1)
			}
			if high > low {
				count = push_unique_u64(mut cands, count, high - 1)
			}
			if low <= 0 && high >= 0 {
				count = push_unique_u64(mut cands, count, 0)
			}
			if low <= 1 && high >= 1 {
				count = push_unique_u64(mut cands, count, 1)
			}
			idx := int(rng.next_u64_bounded(u64(count))!)
			return cands[idx]
		}
	}
	span := high - low
	if span == max_u64 {
		return rng.next_u64()!
	}
	offset := rng.next_u64_bounded(span + 1)!
	return low + offset
}

// sample_bool samples an unbiased boolean.
pub fn sample_bool(mut rng random.Rng) !bool {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	return rng.next_bool()!
}

// sample_f64 samples an f64 according to bounds, nf policy, and bias.
pub fn sample_f64(mut rng random.Rng, low f64, high f64, nf NonFiniteGenPolicy, bias EdgeBias) !f64 {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	bias.validate()!
	if nf == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset non-finite policy')
	}
	if nf == .include_specials && bias.policy == .uniform_only {
		return errors.new_literal(err_invalid_config, .invalid_input, 'include_specials requires edge_weighted bias')
	}
	if !math.is_finite(low) || !math.is_finite(high) || low > high {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid f64 bounds')
	}
	if bias.policy == .edge_weighted {
		roll := rng.next_u64_bounded(1000)!
		if roll < u64(bias.edge_permille) {
			if nf == .include_specials {
				use_special := rng.next_bool()!
				if use_special {
					sidx := int(rng.next_u64_bounded(7)!)
					return match sidx {
						0 { math.f64_from_bits(u64(0x8000000000000000)) }
						1 { 0.0 }
						2 { math.f64_from_bits(u64(0x8000000000000001)) }
						3 { math.f64_from_bits(u64(1)) }
						4 { math.inf(-1) }
						5 { math.inf(1) }
						else { math.nan() }
					}
				}
			}
			mut cands := [8]f64{}
			mut count := 0
			count = push_unique_f64(mut cands, count, low)
			count = push_unique_f64(mut cands, count, high)
			if low <= 0.0 && high >= 0.0 {
				count = push_unique_f64(mut cands, count, 0.0)
			}
			if low <= 1.0 && high >= 1.0 {
				count = push_unique_f64(mut cands, count, 1.0)
			}
			if low <= -1.0 && high >= -1.0 {
				count = push_unique_f64(mut cands, count, -1.0)
			}
			idx := int(rng.next_u64_bounded(u64(count))!)
			return cands[idx]
		}
	}
	if low == high {
		return low
	}
	return rng.uniform_f64(low, high)!
}

// sample_bytes_into fills dst with min_len..max_len random bytes and returns the byte count.
pub fn sample_bytes_into(mut rng random.Rng, min_len int, max_len int, mut dst []u8) !int {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	if min_len < 0 || min_len > max_len {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid byte length range')
	}
	if dst.len < max_len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	span := u64(max_len - min_len)
	n := min_len + int(rng.next_u64_bounded(span + 1)!)
	mut i := 0
	for i < n {
		word := rng.next_u64()!
		rem := n - i
		chunk := if rem < 8 { rem } else { 8 }
		for b in 0 .. chunk {
			dst[i + b] = u8((word >> u64(b * 8)) & u64(0xff))
		}
		i += chunk
	}
	return n
}

// sample_ascii_into fills dst with min_len..max_len printable ASCII bytes and returns the byte count.
pub fn sample_ascii_into(mut rng random.Rng, min_len int, max_len int, mut dst []u8) !int {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	if min_len < 0 || min_len > max_len {
		return errors.new_literal(err_invalid_range, .invalid_input, 'invalid ascii length range')
	}
	if dst.len < max_len {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small')
	}
	span := u64(max_len - min_len)
	n := min_len + int(rng.next_u64_bounded(span + 1)!)
	for i in 0 .. n {
		dst[i] = u8(32 + int(rng.next_u64_bounded(95)!))
	}
	return n
}

// sample_weighted_index samples an index in [0, weights.len) proportional to weights.
pub fn sample_weighted_index(mut rng random.Rng, weights []u64) !int {
	if !rng.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized rng')
	}
	if weights.len == 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'weights must not be empty')
	}
	mut total := u64(0)
	for w in weights {
		total = memory.checked_add_u64(total, w) or {
			errors.destroy_error(err)
			return errors.new_literal(err_limit_exceeded, .limit_exceeded, 'weight sum overflows u64')
		}
	}
	if total == 0 {
		return errors.new_literal(err_empty_domain, .invalid_input, 'weight sum must be > 0')
	}
	pick := rng.next_u64_bounded(total)!
	mut acc := u64(0)
	for i, w in weights {
		if w == 0 {
			continue
		}
		if pick < acc + w {
			return i
		}
		acc += w
	}
	return weights.len - 1
}
