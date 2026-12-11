module check

import base.errors
import kernels.random

pub const version = '0.1.0'
pub const seed_text_max_len = 49 // e.g. xoshiro256ss_v1:<16-hex>:<16-hex>

pub const err_invalid_config = 40001
pub const err_uninitialized = 40002
pub const err_invalid_range = 40003
pub const err_invalid_input = 40004
pub const err_empty_domain = 40005
pub const err_limit_exceeded = 40006
pub const err_property_failed = 40007
pub const err_discards_exhausted = 40008
pub const err_buffer_too_small = 40009
pub const err_invalid_seed_text = 40010
pub const err_invalid_verdict = 40011

const domain_tag_derive = u64(0x6a09e667f3bcc908)
const domain_tag_split_left = u64(0xbb67ae8584caa73b)
const domain_tag_split_right = u64(0x3c6ef372fe94f82b)
const hex_digits = '0123456789abcdef'

pub struct Seed {
	lo_val   u64
	hi_val   u64
	algo_val random.Algorithm
}

// new_seed constructs a Seed with explicit 128-bit components and algorithm.
pub fn new_seed(lo u64, hi u64, algo random.Algorithm) !Seed {
	if algo == .unset {
		return errors.new_literal(err_invalid_config, .invalid_input, 'unset random algorithm')
	}
	return Seed{
		lo_val:   lo
		hi_val:   hi
		algo_val: algo
	}
}

// seed_from_u64 constructs a Seed with lo = value and hi = 0.
pub fn seed_from_u64(value u64, algo random.Algorithm) !Seed {
	return new_seed(value, 0, algo)
}

fn hex_nibble(b u8) int {
	if b >= `0` && b <= `9` {
		return int(b - `0`)
	}
	if b >= `a` && b <= `f` {
		return int(b - `a` + 10)
	}
	return -1
}

fn parse_hex_u64(text string, start int) ?u64 {
	if start < 0 || text.len - start < 16 {
		return none
	}
	mut val := u64(0)
	for i in 0 .. 16 {
		nib := hex_nibble(text[start + i])
		if nib < 0 {
			return none
		}
		val = (val << 4) | u64(nib)
	}
	return val
}

// parse_seed parses a canonical hex seed token <algo>:<16-hex-lo>:<16-hex-hi>.
pub fn parse_seed(text string) !Seed {
	if text == '' || text.len > seed_text_max_len {
		return errors.new_literal(err_invalid_seed_text, .invalid_input, 'invalid seed text length')
	}
	mut algo := random.Algorithm.unset
	mut prefix_len := 0
	if text.len == 42 && text.starts_with('pcg32_v1:') {
		algo = .pcg32_v1
		prefix_len = 8
	} else if text.len == 49 && text.starts_with('xoshiro256ss_v1:') {
		algo = .xoshiro256ss_v1
		prefix_len = 15
	} else {
		return errors.new_literal(err_invalid_seed_text, .invalid_input, 'invalid seed text format')
	}
	if text[prefix_len] != `:` || text[prefix_len + 17] != `:` {
		return errors.new_literal(err_invalid_seed_text, .invalid_input, 'invalid seed text delimiters')
	}
	lo := parse_hex_u64(text, prefix_len + 1) or {
		return errors.new_literal(err_invalid_seed_text, .invalid_input, 'invalid seed lo hex')
	}
	hi := parse_hex_u64(text, prefix_len + 18) or {
		return errors.new_literal(err_invalid_seed_text, .invalid_input, 'invalid seed hi hex')
	}
	return Seed{
		lo_val:   lo
		hi_val:   hi
		algo_val: algo
	}
}

// is_valid reports whether s has a non-unset algorithm.
pub fn (s Seed) is_valid() bool {
	return s.algo_val != .unset
}

// lo returns the low 64 bits of s.
pub fn (s Seed) lo() u64 {
	return s.lo_val
}

// hi returns the high 64 bits of s.
pub fn (s Seed) hi() u64 {
	return s.hi_val
}

// algorithm returns the PRNG algorithm of s.
pub fn (s Seed) algorithm() random.Algorithm {
	return s.algo_val
}

// rng constructs a deterministic random.Rng from s.
pub fn (s Seed) rng() !random.Rng {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized seed')
	}
	return random.seeded(random.Seed{
		lo: s.lo_val
		hi: s.hi_val
	}, s.algo_val)!
}

fn splitmix64(x u64) u64 {
	mut z := x
	z = (z ^ (z >> 30)) * u64(0xbf58476d1ce4e5b9)
	z = (z ^ (z >> 27)) * u64(0x94d049bb133111eb)
	return z ^ (z >> 31)
}

fn derive_with_tag(lo u64, hi u64, index u64, tag u64, algo random.Algorithm) Seed {
	mut h1 := splitmix64(lo ^ tag)
	h1 = splitmix64(h1 + hi + u64(0x9e3779b97f4a7c15))
	h1 = splitmix64(h1 ^ index)
	mut h2 := splitmix64(hi ^ (tag * u64(0x9e3779b97f4a7c15)))
	h2 = splitmix64(h2 + lo + u64(0xbf58476d1ce4e5b9))
	h2 = splitmix64(h2 ^ (index + u64(1)))
	return Seed{
		lo_val:   h1
		hi_val:   h2
		algo_val: algo
	}
}

// split derives two domain-separated child seeds disjoint from derive().
pub fn (s Seed) split() !(Seed, Seed) {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized seed')
	}
	left := derive_with_tag(s.lo_val, s.hi_val, 0, domain_tag_split_left, s.algo_val)
	right := derive_with_tag(s.lo_val, s.hi_val, 0, domain_tag_split_right, s.algo_val)
	return left, right
}

// derive derives a domain-separated child seed for index.
pub fn (s Seed) derive(index u64) !Seed {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized seed')
	}
	return derive_with_tag(s.lo_val, s.hi_val, index, domain_tag_derive, s.algo_val)
}

fn write_hex_u64(mut dst []u8, offset int, val u64) {
	for i in 0 .. 16 {
		shift := u64((15 - i) * 4)
		nib := int((val >> shift) & u64(0xf))
		dst[offset + i] = hex_digits[nib]
	}
}

// format_hex_into writes the canonical hex seed token into dst and returns its byte length.
pub fn (s Seed) format_hex_into(mut dst []u8) !int {
	if !s.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized seed')
	}
	prefix := if s.algo_val == .pcg32_v1 { 'pcg32_v1' } else { 'xoshiro256ss_v1' }
	total := prefix.len + 1 + 16 + 1 + 16
	if dst.len < total {
		return errors.new_literal(err_buffer_too_small, .invalid_input, 'destination buffer too small for seed hex')
	}
	for i in 0 .. prefix.len {
		dst[i] = prefix[i]
	}
	dst[prefix.len] = `:`
	write_hex_u64(mut dst, prefix.len + 1, s.lo_val)
	dst[prefix.len + 17] = `:`
	write_hex_u64(mut dst, prefix.len + 18, s.hi_val)
	return total
}
