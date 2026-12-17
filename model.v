module check

import base.errors
import kernels.random
import memory

pub enum ModelStepOutcome {
	unset
	accepted
	rejected
	mismatch
}

pub struct StepResult {
pub:
	outcome      ModelStepOutcome
	failure_code int
}

pub type ModelInitFn[M, S] = fn (Seed, voidptr) !(M, S)
pub type ModelGenCmdFn[M, C] = fn (mut random.Rng, &M, int, voidptr) !C
pub type ModelStepFn[M, S, C] = fn (mut M, mut S, C, voidptr) StepResult
pub type ModelDestroyFn[M, S] = fn (mut M, mut S, voidptr)

pub struct ModelConfig {
pub:
	seed                Seed
	restarts            int
	steps_per_run       int
	min_accepted_steps  u64
	shrink_policy       ShrinkPolicy
	shrink_match        ShrinkMatchPolicy
	max_shrink_steps    int
	max_shrink_attempts int
}

pub enum ModelStatus {
	unset
	passed
	falsified
	vacuous_transitions
}

pub struct ModelReport[C] {
pub:
	status                  ModelStatus
	passed                  bool
	root_seed               Seed
	failing_seed            Seed
	restarts_run            int
	failing_run             int
	total_steps             u64
	accepted_steps          u64
	rejected_steps          u64
	original_cmd_len        int
	shrunk_cmd_len          int
	mismatch_step           int
	shrink_steps            int
	shrink_attempts         int
	shrink_budget_exhausted bool
	failure_code            int
pub mut:
	failing_commands []C
}

// destroy idempotently releases failing_commands in r.
pub fn (mut r ModelReport[C]) destroy() {
	if r.failing_commands.cap > 0 {
		unsafe { r.failing_commands.free() }
	}
	r.failing_commands = []C{}
}

fn validate_model_config[M, S, C](cfg ModelConfig, init_fn ModelInitFn[M, S], gen_fn ModelGenCmdFn[M, C], step_fn ModelStepFn[M, S, C], destroy_fn ModelDestroyFn[M, S]) ! {
	if !cfg.seed.is_valid() {
		return errors.new_literal(err_invalid_config, .invalid_input, 'invalid model seed')
	}
	if init_fn == unsafe { nil } || gen_fn == unsafe { nil } || step_fn == unsafe { nil }
		|| destroy_fn == unsafe { nil } {
		return errors.new_literal(err_invalid_config, .invalid_input, 'model callbacks must not be nil')
	}
	if cfg.restarts <= 0 || cfg.steps_per_run <= 0 {
		return errors.new_literal(err_invalid_config, .invalid_input, 'restarts and steps_per_run must be > 0')
	}
	if !memory.check_array_metadata_cap(cfg.steps_per_run, u64(sizeof(C))) {
		return errors.new_literal(err_invalid_config, .invalid_input, 'steps_per_run exceeds array capacity limit')
	}
	total_possible := memory.checked_mul_u64(u64(cfg.restarts), u64(cfg.steps_per_run)) or {
		errors.destroy_error(err)
		return errors.new_literal(err_invalid_config, .invalid_input, 'restarts * steps_per_run overflow')
	}
	if cfg.min_accepted_steps < 1 || cfg.min_accepted_steps > total_possible {
		return errors.new_literal(err_invalid_config, .invalid_input, 'min_accepted_steps out of bounds')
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
			if cfg.shrink_match == .unset || cfg.max_shrink_steps <= 0
				|| cfg.max_shrink_attempts < cfg.max_shrink_steps {
				return errors.new_literal(err_invalid_config, .invalid_input, 'invalid enabled shrink config')
			}
		}
	}
}

struct ModelReplayOutcome {
	matched       bool
	mismatch_step int
	failure_code  int
}

fn replay_model_seq[M, S, C](run_seed Seed, seq []C, match_policy ShrinkMatchPolicy, target_code int, init_fn ModelInitFn[M, S], step_fn ModelStepFn[M, S, C], destroy_fn ModelDestroyFn[M, S], user_data voidptr) !ModelReplayOutcome {
	mut m := unsafe { &M(malloc(int(sizeof(M)))) }
	mut s := unsafe { &S(malloc(int(sizeof(S)))) }
	defer {
		unsafe {
			free(m)
			free(s)
		}
	}
	init_m, init_s := init_fn(run_seed, user_data)!
	unsafe {
		*m = init_m
		*s = init_s
	}
	for i, cmd in seq {
		res := step_fn(mut m, mut s, cmd, user_data)
		match res.outcome {
			.unset {
				destroy_fn(mut m, mut s, user_data)
				return errors.new_literal(err_invalid_verdict, .invalid_input, 'model step returned unset outcome')
			}
			.mismatch {
				matches := match_policy == .any_fail || res.failure_code == target_code
				destroy_fn(mut m, mut s, user_data)
				if matches {
					return ModelReplayOutcome{
						matched:       true
						mismatch_step: i
						failure_code:  res.failure_code
					}
				}
				return ModelReplayOutcome{
					mismatch_step: -1
				}
			}
			else {}
		}
	}
	destroy_fn(mut m, mut s, user_data)
	return ModelReplayOutcome{
		mismatch_step: -1
	}
}

// run_model executes stateful model-based testing with restarts and command-sequence shrinking.
pub fn run_model[M, S, C](cfg ModelConfig, init_fn ModelInitFn[M, S], gen_fn ModelGenCmdFn[M, C], step_fn ModelStepFn[M, S, C], destroy_fn ModelDestroyFn[M, S], user_data voidptr) !ModelReport[C] {
	validate_model_config(cfg, init_fn, gen_fn, step_fn, destroy_fn)!
	mut cmds := []C{cap: cfg.steps_per_run}
	defer {
		if cmds.cap > 0 {
			unsafe { cmds.free() }
		}
	}
	mut rng := unsafe { &random.Rng(malloc_noscan(int(sizeof(random.Rng)))) }
	mut m := unsafe { &M(malloc(int(sizeof(M)))) }
	mut s := unsafe { &S(malloc(int(sizeof(S)))) }
	defer {
		unsafe {
			free(rng)
			free(m)
			free(s)
		}
	}
	mut total_steps := u64(0)
	mut accepted_steps := u64(0)
	mut rejected_steps := u64(0)
	for r in 0 .. cfg.restarts {
		run_seed := cfg.seed.derive(u64(r))!
		r_val := run_seed.rng()!
		init_m, init_s := init_fn(run_seed, user_data)!
		unsafe {
			*rng = r_val
			*m = init_m
			*s = init_s
		}
		cmds.clear()
		mut mismatch_idx := -1
		mut mismatch_code := 0
		for step_idx in 0 .. cfg.steps_per_run {
			cmd := gen_fn(mut rng, m, step_idx, user_data) or {
				destroy_fn(mut m, mut s, user_data)
				return err
			}
			cmds << cmd
			res := step_fn(mut m, mut s, cmd, user_data)
			total_steps++
			match res.outcome {
				.unset {
					destroy_fn(mut m, mut s, user_data)
					return errors.new_literal(err_invalid_verdict, .invalid_input, 'model step returned unset outcome')
				}
				.accepted {
					accepted_steps++
				}
				.rejected {
					rejected_steps++
				}
				.mismatch {
					mismatch_idx = step_idx
					mismatch_code = res.failure_code
					break
				}
			}
		}
		destroy_fn(mut m, mut s, user_data)
		if mismatch_idx >= 0 {
			orig_len := mismatch_idx + 1
			mut best := []C{cap: orig_len}
			mut ok_best := false
			defer {
				if !ok_best && best.cap > 0 {
					unsafe { best.free() }
				}
			}
			for i in 0 .. orig_len {
				best << cmds[i]
			}
			mut best_mismatch_step := mismatch_idx
			mut best_code := mismatch_code
			mut shrink_steps := 0
			mut shrink_attempts := 0
			mut budget_exhausted := false
			if cfg.shrink_policy == .enabled && best.len > 1 {
				mut trial := []C{cap: orig_len}
				defer {
					if trial.cap > 0 {
						unsafe { trial.free() }
					}
				}
				mut chunk := best.len / 2
				for chunk >= 1 {
					if shrink_steps >= cfg.max_shrink_steps
						|| shrink_attempts >= cfg.max_shrink_attempts {
						budget_exhausted = true
						break
					}
					mut improved := false
					mut start := 0
					for start < best.len {
						end := if start + chunk < best.len { start + chunk } else { best.len }
						if best.len - (end - start) == 0 {
							start += chunk
							continue
						}
						if shrink_steps >= cfg.max_shrink_steps
							|| shrink_attempts >= cfg.max_shrink_attempts {
							budget_exhausted = true
							break
						}
						trial.clear()
						for k in 0 .. start {
							trial << best[k]
						}
						for k in end .. best.len {
							trial << best[k]
						}
						shrink_attempts++
						rep := replay_model_seq(run_seed, trial, cfg.shrink_match, mismatch_code,
							init_fn, step_fn, destroy_fn, user_data)!
						if rep.matched {
							best.clear()
							for k in 0 .. (rep.mismatch_step + 1) {
								best << trial[k]
							}
							best_mismatch_step = rep.mismatch_step
							best_code = rep.failure_code
							shrink_steps++
							improved = true
							break
						}
						start += chunk
					}
					if budget_exhausted {
						break
					}
					if !improved {
						chunk = chunk / 2
					}
					if best.len <= 1 {
						break
					}
				}
			}
			ok_best = true
			return ModelReport[C]{
				status:                  .falsified
				passed:                  false
				root_seed:               cfg.seed
				failing_seed:            run_seed
				restarts_run:            r + 1
				failing_run:             r
				total_steps:             total_steps
				accepted_steps:          accepted_steps
				rejected_steps:          rejected_steps
				original_cmd_len:        orig_len
				shrunk_cmd_len:          best.len
				mismatch_step:           best_mismatch_step
				shrink_steps:            shrink_steps
				shrink_attempts:         shrink_attempts
				shrink_budget_exhausted: budget_exhausted
				failure_code:            best_code
				failing_commands:        best
			}
		}
	}
	status := if accepted_steps < cfg.min_accepted_steps {
		ModelStatus.vacuous_transitions
	} else {
		ModelStatus.passed
	}
	return ModelReport[C]{
		status:         status
		passed:         status == .passed
		root_seed:      cfg.seed
		restarts_run:   cfg.restarts
		total_steps:    total_steps
		accepted_steps: accepted_steps
		rejected_steps: rejected_steps
	}
}
