module check

import base.errors

pub enum CheckVerdict {
	unset
	pass
	fail
	discard
}

pub struct Verdict {
pub:
	status       CheckVerdict
	failure_code int
}

// verdict_pass constructs a passing property Verdict.
pub fn verdict_pass() Verdict {
	return Verdict{
		status:       .pass
		failure_code: 0
	}
}

// verdict_fail constructs a failing property Verdict with failure_code.
pub fn verdict_fail(failure_code int) Verdict {
	return Verdict{
		status:       .fail
		failure_code: failure_code
	}
}

// verdict_discard constructs a discarded property Verdict.
pub fn verdict_discard() Verdict {
	return Verdict{
		status:       .discard
		failure_code: 0
	}
}

pub type PropertyFn[T] = fn (value T, user_data voidptr) Verdict

pub enum ValueLifetime {
	unset
	value_pod
	owned_drop
}

pub type DropFn[T] = fn (mut T)

pub enum PropertyStatus {
	unset
	passed
	falsified
	exhausted_discards
	generator_failed
}

pub struct PropertyConfig {
pub:
	seed                Seed
	cases               int
	max_discards        int
	min_size            int
	max_size            int
	shrink_policy       ShrinkPolicy
	shrink_match        ShrinkMatchPolicy
	max_shrink_steps    int
	max_shrink_attempts int
	value_lifetime      ValueLifetime
}

pub struct PropertyReport[T] {
	lifetime ValueLifetime
	drop_fn  DropFn[T] = unsafe { nil }
pub:
	status                  PropertyStatus
	passed                  bool
	root_seed               Seed
	failing_seed            Seed
	cases_run               int
	discards                int
	failing_case_index      int
	failing_case_size       int
	shrink_steps            int
	shrink_attempts         int
	shrink_budget_exhausted bool
	failure_code            int
	has_counterexample      bool
pub mut:
	counterexample T
}

// destroy idempotently releases any owned counterexample in r.
pub fn (mut r PropertyReport[T]) destroy() {
	if r.has_counterexample && r.lifetime == .owned_drop && r.drop_fn != unsafe { nil } {
		r.drop_fn(mut r.counterexample)
	}
	r.has_counterexample = false
	r.drop_fn = unsafe { nil }
}

fn validate_property_config[T](cfg PropertyConfig, gen Gen[T], prop PropertyFn[T], shrinker Shrinker[T], drop_fn DropFn[T]) ! {
	if !cfg.seed.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid property seed')
	}
	if !gen.is_valid() {
		return errors.new_literal(err_uninitialized, .invalid_input, 'uninitialized generator')
	}
	if prop == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'property function must not be nil')
	}
	if cfg.cases <= 0 || cfg.max_discards < 0 || cfg.min_size < 0 || cfg.max_size < cfg.min_size {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid property case or size bounds')
	}
	match cfg.shrink_policy {
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unset shrink_policy')
		}
		.disabled {
			if cfg.shrink_match != .unset || cfg.max_shrink_steps != 0
				|| cfg.max_shrink_attempts != 0 {
				return errors.new_literal(err_invalid_config, .invalid_input, 'disabled shrinker requires unset shrink_match and zero budgets')
			}
		}
		.enabled {
			if !shrinker.is_valid() || cfg.shrink_match == .unset || cfg.max_shrink_steps <= 0
				|| cfg.max_shrink_attempts < cfg.max_shrink_steps {
				return errors.new_literal(err_invalid_config, .invalid_input, 'invalid enabled shrink config')
			}
		}
	}
	match cfg.value_lifetime {
		.unset {
			return errors.new_literal(err_invalid_config, .invalid_input, 'unset value_lifetime')
		}
		.value_pod {
			if drop_fn != unsafe { nil } {
				return errors.new_literal(err_invalid_config, .invalid_input, 'value_pod requires nil drop_fn')
			}
		}
		.owned_drop {
			if drop_fn == unsafe { nil } {
				return errors.new_literal(err_invalid_config, .invalid_input, 'owned_drop requires non-nil drop_fn')
			}
		}
	}
}

fn compute_case_size(min_size int, max_size int, attempt_index u64) int {
	if min_size == max_size {
		return min_size
	}
	span := (u64(max_size) - u64(min_size)) + u64(1)
	return int(u64(min_size) + (attempt_index % span))
}

// run_property executes a property test with deterministic seed derivation and shrinking.
pub fn run_property[T](cfg PropertyConfig, gen Gen[T], prop PropertyFn[T], shrinker Shrinker[T], drop_fn DropFn[T], user_data voidptr) !PropertyReport[T] {
	validate_property_config(cfg, gen, prop, shrinker, drop_fn)!
	mut cases_run := 0
	mut discards := 0
	mut attempt_index := u64(0)
	for cases_run < cfg.cases {
		size := compute_case_size(cfg.min_size, cfg.max_size, attempt_index)
		case_seed := cfg.seed.derive(attempt_index)!
		mut val := gen.sample(case_seed, size) or {
			errors.destroy_error(err)
			return PropertyReport[T]{
				lifetime:           cfg.value_lifetime
				drop_fn:            drop_fn
				status:             .generator_failed
				passed:             false
				root_seed:          cfg.seed
				failing_seed:       case_seed
				cases_run:          cases_run
				discards:           discards
				failing_case_index: cases_run
				failing_case_size:  size
			}
		}
		v := prop(val, user_data)
		if v.status == .unset {
			if cfg.value_lifetime == .owned_drop {
				drop_fn(mut val)
			}
			return errors.new_literal(err_invalid_verdict, .invalid_input, 'property returned unset verdict')
		}
		if v.status == .pass {
			if cfg.value_lifetime == .owned_drop {
				drop_fn(mut val)
			}
			cases_run++
			attempt_index++
			continue
		}
		if v.status == .discard {
			if cfg.value_lifetime == .owned_drop {
				drop_fn(mut val)
			}
			if discards >= cfg.max_discards {
				reported_discards := if discards < max_int { discards + 1 } else { discards }
				return PropertyReport[T]{
					lifetime:  cfg.value_lifetime
					drop_fn:   drop_fn
					status:    .exhausted_discards
					passed:    false
					root_seed: cfg.seed
					cases_run: cases_run
					discards:  reported_discards
				}
			}
			discards++
			attempt_index++
			continue
		}
		// v.status == .fail
		mut best := val
		orig_code := v.failure_code
		mut best_code := orig_code
		mut shrink_steps := 0
		mut shrink_attempts := 0
		mut budget_exhausted := false
		if cfg.shrink_policy == .enabled {
			mut cand_attempt := 0
			for {
				mut cand := shrinker.candidate(best, cand_attempt) or { break }
				if shrink_steps >= cfg.max_shrink_steps
					|| shrink_attempts >= cfg.max_shrink_attempts {
					if cfg.value_lifetime == .owned_drop {
						drop_fn(mut cand)
					}
					budget_exhausted = true
					break
				}
				shrink_attempts++
				cv := prop(cand, user_data)
				if cv.status == .unset {
					if cfg.value_lifetime == .owned_drop {
						drop_fn(mut cand)
						drop_fn(mut best)
					}
					return errors.new_literal(err_invalid_verdict, .invalid_input, 'property returned unset verdict during shrink')
				}
				matches := cv.status == .fail
					&& (cfg.shrink_match == .any_fail || cv.failure_code == orig_code)
				if matches {
					if cfg.value_lifetime == .owned_drop {
						drop_fn(mut best)
					}
					best = cand
					best_code = cv.failure_code
					shrink_steps++
					cand_attempt = 0
				} else {
					if cfg.value_lifetime == .owned_drop {
						drop_fn(mut cand)
					}
					cand_attempt++
				}
			}
		}
		return PropertyReport[T]{
			lifetime:                cfg.value_lifetime
			drop_fn:                 drop_fn
			status:                  .falsified
			passed:                  false
			root_seed:               cfg.seed
			failing_seed:            case_seed
			cases_run:               cases_run + 1
			discards:                discards
			failing_case_index:      cases_run
			failing_case_size:       size
			shrink_steps:            shrink_steps
			shrink_attempts:         shrink_attempts
			shrink_budget_exhausted: budget_exhausted
			failure_code:            best_code
			has_counterexample:      true
			counterexample:          best
		}
	}
	return PropertyReport[T]{
		lifetime:  cfg.value_lifetime
		drop_fn:   drop_fn
		status:    .passed
		passed:    true
		root_seed: cfg.seed
		cases_run: cases_run
		discards:  discards
	}
}

// property runs run_property and returns an error if the property did not pass.
pub fn property[T](cfg PropertyConfig, gen Gen[T], prop PropertyFn[T], shrinker Shrinker[T], drop_fn DropFn[T], user_data voidptr) !PropertyReport[T] {
	mut rep := run_property[T](cfg, gen, prop, shrinker, drop_fn, user_data)!
	if rep.status == .passed {
		return rep
	}
	st := rep.status
	rep.destroy()
	match st {
		.falsified {
			return errors.new_literal(err_property_failed, .conflict, 'property falsified')
		}
		.exhausted_discards {
			return errors.new_literal(err_discards_exhausted, .limit_exceeded, 'property discards exhausted')
		}
		else {
			return errors.new_literal(err_invalid_input, .invalid_input, 'property generator failed')
		}
	}
}
