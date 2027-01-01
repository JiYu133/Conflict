class_name PlayerTurnController
extends Node

## Owns player body yaw during locomotion, turn clips and landing transitions.
## Look owns the view angles. Animation provides the turn clip's progress.

var _player: BasePlayer
var _look: PlayerLookController
var _movement: PlayerMovementController
var _animation: PlayerAnimationController
var _config: MovementConfig

var _turning := false
var _turn_state := PlayerAnimationController.State.IDLE
var _turn_angle := 0.0
var _last_progress := 0.0
var _clip_length := 0.0
var _playback_speed := 1.0
var _turn_block_reason := "none"
var _forced_turning := false
var _yaw_blend_remaining: float = 0.0
var _yaw_blend_duration: float = 0.0
var _yaw_blend_start: float = 0.0
var _yaw_blend_target: float = 0.0
var _moving_yaw_velocity: float = 0.0
var _moving_forced_turn: bool = false

const AI_BODY_TURN_SPEED_DEGREES := 150.0


func initialize(player: BasePlayer, look: PlayerLookController, movement: PlayerMovementController, animation: PlayerAnimationController, config: MovementConfig) -> void:
	_player = player
	_look = look
	_movement = movement
	_animation = animation
	_config = config
	if not movement.landed.is_connected(_on_landed):
		movement.landed.connect(_on_landed)


func _physics_process(delta: float) -> void:
	if not _player or not _config or _player.is_ai_player:
		return
	if not _player.is_alive or _player.is_ragdolled or not _player.is_on_floor() \
			or not (_player.controllable or _player.is_ai_player):
		cancel_turn_and_blend()
		_turn_block_reason = "not_turnable"
		return
	if _movement.is_prone_rolling() or _player.stance_controller.is_prone_transitioning():
		cancel_turn_and_blend()
		_turn_block_reason = "prone_roll" if _movement.is_prone_rolling() else "prone_transition"
		return
	if _yaw_blend_remaining > 0.0:
		_update_yaw_blend(delta)
		return
	if _turning:
		_process_turn(delta)
		return
	if not _player.is_ai_player and _movement.has_horizontal_motion() and not _is_prone():
		sync_moving_body_yaw(delta)
		return
	_moving_yaw_velocity = 0.0
	_moving_forced_turn = false
	_try_start_turn()
	if _player.is_ai_player:
		if _movement.has_horizontal_motion():
			sync_moving_body_yaw(delta)
		elif not _turning and (not _config.turn_in_place_enabled or _turn_block_reason == "missing_clip"):
			_step_body_turn(_get_body_yaw_offset(), delta)


## Ground locomotion writes body yaw on the physics clock.
func sync_moving_body_yaw(delta: float) -> void:
	if not (_player.controllable or _player.is_ai_player) or _player.is_ragdolled or not _player.is_on_floor() \
			or not _movement.has_horizontal_motion():
		return
	if _player.stance_controller.is_prone_or_transitioning() or _turning or _yaw_blend_remaining > 0.0:
		return
	if _look.is_free_look_active() or _animation.get_current_state() == PlayerAnimationController.State.LAND:
		_moving_yaw_velocity = 0.0
		_moving_forced_turn = false
		return
	_step_moving_body(delta)


func _step_moving_body(delta: float) -> void:
	var travel_yaw := _get_moving_body_target_yaw()
	if _player.is_ai_player:
		_step_body_turn(angle_difference(_player.rotation.y, travel_yaw), delta)
		return
	var view_offset := _get_body_yaw_offset()
	var full_follow_degrees := _config.sprint_forced_turn_angle_degrees if _movement.is_sprinting() \
		else _config.moving_forced_turn_angle_degrees
	var full_follow := deg_to_rad(full_follow_degrees)
	var view_follow := smoothstep(full_follow * 0.4, full_follow, absf(view_offset))
	_moving_forced_turn = view_follow >= 1.0
	_turn_block_reason = "moving_realign" if _moving_forced_turn else "moving"
	var travel_bias := travel_yaw - _look.get_base_yaw()
	_step_body_turn(view_offset + travel_bias * (1.0 - view_follow), delta, view_follow)


func _step_body_turn(offset: float, delta: float, view_follow: float = 0.0) -> void:
	var speed_degrees := _config.moving_body_turn_speed_degrees
	if _player.is_ai_player:
		speed_degrees = minf(speed_degrees, AI_BODY_TURN_SPEED_DEGREES)
		var max_step := deg_to_rad(speed_degrees) * delta
		_player.rotation.y += clampf(offset, -max_step, max_step)
		return
	if _movement.is_sprinting():
		speed_degrees = _config.sprint_body_turn_speed_degrees
	var acceleration := deg_to_rad(_config.moving_body_turn_acceleration_degrees) * (1.0 + view_follow)
	speed_degrees = lerpf(speed_degrees, maxf(speed_degrees, _config.moving_forced_turn_speed_degrees), view_follow)
	if _moving_yaw_velocity * offset <= 0.0:
		_moving_yaw_velocity = 0.0
	var stopping_speed := sqrt(2.0 * acceleration * absf(offset))
	var target_speed := signf(offset) * minf(deg_to_rad(speed_degrees), stopping_speed)
	_moving_yaw_velocity = move_toward(_moving_yaw_velocity, target_speed, acceleration * delta)
	var step := clampf(_moving_yaw_velocity * delta, minf(offset, 0.0), maxf(offset, 0.0))
	if step == offset:
		_moving_yaw_velocity = 0.0
	_player.rotation.y += step


func _get_horizontal_velocity_yaw() -> float:
	var horizontal_velocity := Vector2(_player.velocity.x, _player.velocity.z)
	if horizontal_velocity.length_squared() <= 0.0001:
		return _look.get_base_yaw()
	return atan2(-horizontal_velocity.x, -horizontal_velocity.y)


func _get_moving_body_target_yaw() -> float:
	var view_yaw := _look.get_base_yaw()
	var velocity_yaw := _get_horizontal_velocity_yaw()
	var offset := angle_difference(view_yaw, velocity_yaw)
	var cutoff := deg_to_rad(_config.moving_body_velocity_yaw_threshold_degrees)
	if _player.is_ai_player:
		return view_yaw if absf(offset) > cutoff else velocity_yaw
	var bias := _config.sprint_body_travel_bias_degrees if _movement.is_sprinting() else _config.walk_body_travel_bias_degrees
	var forward_weight := 1.0 - smoothstep(cutoff * 0.7, maxf(cutoff, 0.001), absf(offset))
	return view_yaw + sin(offset) * deg_to_rad(bias) * forward_weight


func _begin_yaw_blend() -> void:
	_yaw_blend_duration = maxf(_config.turn_transition_time, 0.001)
	_yaw_blend_remaining = _yaw_blend_duration
	_yaw_blend_start = _player.rotation.y
	_yaw_blend_target = _get_moving_body_target_yaw()


func _update_yaw_blend(delta: float) -> void:
	if _yaw_blend_remaining <= 0.0:
		return
	_yaw_blend_remaining = maxf(_yaw_blend_remaining - delta, 0.0)
	if not _player.is_ai_player and not _is_prone():
		if not _look.is_free_look_active():
			if _movement.has_horizontal_motion():
				_step_moving_body(delta)
			else:
				_moving_forced_turn = false
				var travel_bias := _get_moving_body_target_yaw() - _look.get_base_yaw()
				_step_body_turn(_get_body_yaw_offset() + travel_bias, delta)
		else:
			_moving_forced_turn = false
			_moving_yaw_velocity = 0.0
		return
	var progress := 1.0 - _yaw_blend_remaining / _yaw_blend_duration
	var weight := smoothstep(0.0, 1.0, progress)
	_player.rotation.y = lerp_angle(_yaw_blend_start, _yaw_blend_target, weight)


func is_turning() -> bool:
	return _turning


func get_turn_progress() -> float:
	return _last_progress if _turning else 0.0

func get_debug_snapshot() -> Dictionary:
	var prone_turn := _turn_state in [PlayerAnimationController.State.PRONE_TURN_LEFT, PlayerAnimationController.State.PRONE_TURN_RIGHT]
	var direction := "left" if _turn_state in [PlayerAnimationController.State.TURN_LEFT, PlayerAnimationController.State.CROUCH_TURN_LEFT, PlayerAnimationController.State.PRONE_TURN_LEFT] else "right" if _turn_state in [PlayerAnimationController.State.TURN_RIGHT, PlayerAnimationController.State.CROUCH_TURN_RIGHT, PlayerAnimationController.State.PRONE_TURN_RIGHT] else "none"
	return {
		"turning": _turning,
		"direction": direction,
		"prone_turn_direction": direction if prone_turn else "none",
		"is_prone_turn": prone_turn,
		"is_crawl_turn": prone_turn and _movement != null and _movement.has_horizontal_motion(),
		"playback_speed": _playback_speed,
		"forced_turning": _forced_turning or _moving_forced_turn,
		"remaining_angle": _get_body_yaw_offset(),
		"remaining_turn_angle": _turn_angle * (1.0 - _last_progress) if _turning else 0.0,
		"block_reason": _turn_block_reason,
	}


func cancel_turn_and_blend() -> void:
	_cancel_turn()
	_yaw_blend_remaining = 0.0
	_moving_yaw_velocity = 0.0
	_moving_forced_turn = false


func _get_body_yaw_offset() -> float:
	return _look.get_body_yaw_offset() if _look else 0.0


func _try_start_turn() -> void:
	# Entry/exit and crouch-to-prone phases own the complete skeleton. Starting
	# a turn here would replace their direct AnimationPlayer clip mid-transition.
	if not _config.turn_in_place_enabled or not _animation \
			or (_player.stance_controller and _player.stance_controller.is_prone_transitioning()):
		return
	var offset := _get_body_yaw_offset()
	var abs_offset := absf(offset)
	var forced := not _is_prone() and abs_offset >= deg_to_rad(_config.forced_turn_angle_degrees)
	if not forced and _animation.get_current_state() != PlayerAnimationController.State.IDLE and not _is_prone():
		return
	if abs_offset < deg_to_rad(_config.turn_trigger_angle_degrees):
		_turn_block_reason = "below_trigger"
		return
	_turn_state = _get_turn_state_for_offset(offset)
	_turn_angle = clampf(offset, -deg_to_rad(_config.turn_clip_authored_angle_degrees), deg_to_rad(_config.turn_clip_authored_angle_degrees))
	_clip_length = _animation.get_turn_clip_length(_turn_state)
	if _clip_length <= 0.0:
		_turn_block_reason = "missing_clip"
		return
	_last_progress = 0.0
	_turning = true
	_forced_turning = forced
	_animation.begin_external_turn(_turn_state, _get_playback_speed())
	_turn_block_reason = "active"
	_movement.set_turn_constraint(true, _config.turn_constrained_speed_ratio, _config.turn_constrained_acceleration_ratio)


func _process_turn(delta: float = 0.0) -> void:
	if _player.stance_controller and _player.stance_controller.is_prone_transitioning():
		_cancel_turn()
		return
	# Prone crawling still uses the authored turn clip. Standing/crouched turns
	# are cancelled by locomotion as before.
	if _movement.has_horizontal_motion() and not _is_prone() and (not _forced_turning or not _player.is_ai_player):
		_exit_turn_to_locomotion()
		return
	var offset := _get_body_yaw_offset()
	var opposite_state := _get_turn_state_for_offset(offset)
	if opposite_state != _turn_state and opposite_state != PlayerAnimationController.State.IDLE:
		_restart_turn(opposite_state)
		return
	_animation.advance_external_turn(delta)
	var progress := _animation.get_turn_playback_progress(_clip_length)
	progress = clampf(progress, _last_progress, 1.0)
	# Imported turn clips have their root yaw neutralized. Rotate the gameplay
	# body for every stance so the camera/body offset is actually consumed.
	var step := _turn_angle * (progress - _last_progress)
	if not _player.is_ai_player and not _is_prone():
		step = clampf(step, minf(offset, 0.0), maxf(offset, 0.0))
	_player.rotate_y(step)
	_last_progress = progress
	_animation.set_turn_playback_speed(_get_playback_speed())
	if progress >= 0.999:
		if _forced_turning and absf(_get_body_yaw_offset()) >= deg_to_rad(_config.turn_trigger_angle_degrees):
			_restart_turn(_get_turn_state_for_offset(_get_body_yaw_offset()))
			return
		_turning = false
		_forced_turning = false
		_movement.set_turn_constraint(false)
		_animation.end_external_turn()
		_turn_block_reason = "completed"


func _exit_turn_to_locomotion() -> void:
	_turning = false
	_forced_turning = false
	_last_progress = 0.0
	_movement.set_turn_constraint(false)
	_animation.end_external_turn()
	if not _player.is_ai_player:
		_begin_yaw_blend()


func _get_turn_state_for_offset(offset: float) -> PlayerAnimationController.State:
	if absf(offset) < deg_to_rad(_config.turn_trigger_angle_degrees):
		return PlayerAnimationController.State.IDLE
	var left := offset > 0.0
	if _is_prone():
		return PlayerAnimationController.State.PRONE_TURN_LEFT if left else PlayerAnimationController.State.PRONE_TURN_RIGHT
	if _movement.is_crouched_locomotion():
		return PlayerAnimationController.State.CROUCH_TURN_LEFT if left else PlayerAnimationController.State.CROUCH_TURN_RIGHT
	return PlayerAnimationController.State.TURN_LEFT if left else PlayerAnimationController.State.TURN_RIGHT


func _is_prone() -> bool:
	var stance := _player.stance_controller
	return stance.is_prone() and not stance.is_prone_transitioning()


func _restart_turn(next_state: PlayerAnimationController.State) -> void:
	var clip_length := _animation.get_turn_clip_length(next_state)
	if clip_length <= 0.0:
		_cancel_turn()
		return
	_turn_state = next_state
	_forced_turning = _forced_turning or (not _is_prone() and absf(_get_body_yaw_offset()) >= deg_to_rad(_config.forced_turn_angle_degrees))
	_turn_angle = clampf(_get_body_yaw_offset(), -deg_to_rad(_config.turn_clip_authored_angle_degrees), deg_to_rad(_config.turn_clip_authored_angle_degrees))
	_clip_length = clip_length
	_last_progress = 0.0
	_animation.begin_external_turn(_turn_state, _get_playback_speed())


func _get_playback_speed() -> float:
	var trigger := deg_to_rad(_config.turn_trigger_angle_degrees)
	var limit := deg_to_rad(_config.turn_view_limit_degrees)
	var t := inverse_lerp(trigger, maxf(limit, trigger + 0.001), absf(_get_body_yaw_offset()))
	var speed := lerpf(_config.turn_min_playback_speed, _config.turn_max_playback_speed, clampf(t, 0.0, 1.0))
	if _is_prone():
		# Prone in-place turns are intentionally fixed-speed; crawl turns only
		# apply their independent multiplier.
		speed = _config.prone_turn_min_playback_speed
		if _movement.has_horizontal_motion():
			speed *= _config.prone_crawl_turn_speed_multiplier
	if _player.is_ai_player and absf(_turn_angle) > 0.001:
		var max_speed := deg_to_rad(AI_BODY_TURN_SPEED_DEGREES) * _clip_length / absf(_turn_angle)
		speed = minf(speed, max_speed)
	elif not _is_prone() and absf(_turn_angle) > 0.001:
		var max_speed := deg_to_rad(_config.moving_body_turn_speed_degrees) * _clip_length / absf(_turn_angle)
		speed = minf(speed, max_speed)
	_playback_speed = speed
	return speed


func _cancel_turn() -> void:
	if not _turning:
		return
	_turning = false
	_forced_turning = false
	_last_progress = 0.0
	_movement.set_turn_constraint(false)
	if _animation:
		_animation.end_external_turn()
	_turn_block_reason = "cancelled"


func _on_landed() -> void:
	if not _config or not _config.turn_in_place_enabled or not _look:
		return
	if absf(_get_body_yaw_offset()) < deg_to_rad(_config.turn_trigger_angle_degrees):
		return
	if _player.is_ai_player:
		return
	# Reuse the same body-yaw transition used when a turn clip is interrupted
	# by locomotion. Landing no longer starts a separate hard turn path.
	_begin_yaw_blend()
