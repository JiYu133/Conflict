class_name PlayerMovementController
extends Node

## 移动输入、速度积分与角色碰撞响应。

signal jumped
signal landed
## AI 请求的小跑步态。
signal started_running
signal stopped_running
## 按住冲刺输入或 AI 请求疾跑时激活。
signal started_sprinting
signal stopped_sprinting

enum Pace { WALK, RUN, SPRINT }

enum LocomotionMode {
	STAND,
	CROUCH,
	PRONE,
}
const CROUCH_STANCE_THRESHOLD := 0.3
const FAST_MOVEMENT_STANCE_LIMIT := 0.05
const VELOCITY_DEAD_ZONE_SQUARED := 0.001


# 私有变量 ────────────────────────────────────────────────
var _player: BasePlayer
var _config: PlayerConfig
var _velocity: Vector3
var _pace := Pace.WALK
var _was_on_floor: bool = true
var _was_controllable: bool = true

var _gait_phase: float = 0.0
var _burst_timer: float = 0.0
var _had_input: bool = false
var _locomotion_direction_world: Vector3 = Vector3.ZERO

var _sprint_suppressed_until_release: bool = false

var _camera_controller: PlayerCameraController = null
var _turn_constraint_active: bool = false
var _turn_speed_ratio: float = 1.0
var _turn_acceleration_ratio: float = 1.0
## Debug-only Bot motion override. It still uses CharacterBody3D.move_and_slide().
var _test_motion_active: bool = false
var _test_motion_velocity: Vector3 = Vector3.ZERO
var _ai_motion_active: bool = false
var _ai_motion_velocity: Vector3 = Vector3.ZERO
## Virtual player input used by runtime AI. It feeds the same locomotion
## calculation as keyboard input; it never writes a world velocity directly.
var _ai_input_active: bool = false
var _ai_input_direction: Vector3 = Vector3.ZERO
var _ai_input_running: bool = false
var _ai_input_sprinting: bool = false
var _prone_roll_cooldown: float = 0.0
var _prone_roll_timer: float = 0.0
var _prone_roll_duration: float = 0.0
## The authored clips are 2.5-3.27s long, but only the configured opening
## window should propel the CharacterBody. Camera/animation timing stays on
## _prone_roll_timer so visual playback cannot turn into a multi-metre slide.
var _prone_roll_motion_timer: float = 0.0
var _prone_rolling: bool = false
var _prone_roll_direction: float = 0.0
var _prone_roll_world_direction: Vector3 = Vector3.ZERO


func is_running() -> bool:
	return _pace == Pace.RUN

func is_sprinting() -> bool:
	return _pace == Pace.SPRINT


func suppress_sprint_until_release() -> void:
	_sprint_suppressed_until_release = true
	_exit_sprint()

func is_prone_rolling() -> bool:
	return _prone_rolling


func get_prone_roll_progress() -> float:
	if not _prone_rolling or _prone_roll_duration <= 0.0:
		return 0.0
	return clampf(1.0 - _prone_roll_timer / _prone_roll_duration, 0.0, 1.0)

func get_locomotion_direction_world() -> Vector3:
	return _locomotion_direction_world


func has_horizontal_motion() -> bool:
	return is_instance_valid(_player) and Vector2(_player.velocity.x, _player.velocity.z).length_squared() > 0.01

func _set_locomotion_direction_from_world(world_direction: Vector3) -> void:
	var horizontal := Vector3(world_direction.x, 0.0, world_direction.z)
	if horizontal.length_squared() > 0.000001:
		_locomotion_direction_world = horizontal.normalized()

## Single source of truth for the three gameplay locomotion postures.
func get_locomotion_mode() -> LocomotionMode:
	if _player and _player.stance_controller \
			and _player.stance_controller.is_prone_or_transitioning():
		return LocomotionMode.PRONE
	var stance_value := _player.stance_controller.get_stance_value() if _player and _player.stance_controller else 0.0
	return LocomotionMode.CROUCH if stance_value >= CROUCH_STANCE_THRESHOLD else LocomotionMode.STAND


func is_crouched_locomotion() -> bool:
	return get_locomotion_mode() == LocomotionMode.CROUCH

## Ends a prone-only action before another system changes the player's pose.
## This keeps roll velocity, camera banking, and the direct animation override
## from leaking into an exit transition or a later control-state restore.
func cancel_prone_roll() -> void:
	if not _prone_rolling:
		return
	_prone_rolling = false
	_prone_roll_direction = 0.0
	_prone_roll_world_direction = Vector3.ZERO
	_prone_roll_timer = 0.0
	_prone_roll_duration = 0.0
	_prone_roll_motion_timer = 0.0
	_velocity.x = 0.0
	_velocity.z = 0.0
	if _player:
		_player.velocity.x = 0.0
		_player.velocity.z = 0.0

func set_turn_constraint(active: bool, speed_ratio: float = 1.0, acceleration_ratio: float = 1.0) -> void:
	_turn_constraint_active = active
	_turn_speed_ratio = clampf(speed_ratio, 0.0, 1.0)
	_turn_acceleration_ratio = clampf(acceleration_ratio, 0.0, 1.0)

func get_max_speed() -> float:
	if not _config:
		return 4.0
	var base := _get_ground_speed()
	if _player and _player.health_system:
		base *= _player.health_system.get_movement_speed_multiplier()
	return base


func _get_ground_speed() -> float:
	if is_sprinting():
		return _config.sprint_speed
	if is_running():
		return _config.run_speed
	var stance_value := _player.stance_controller.get_stance_value() if _player and _player.stance_controller else 0.0
	return lerpf(_config.walk_speed, _config.crouch_speed, stance_value)


func initialize(player: BasePlayer, config: PlayerConfig, camera_controller: PlayerCameraController) -> void:
	_player = player
	_config = config
	_camera_controller = camera_controller
	_velocity = Vector3.ZERO

func set_test_motion_velocity(world_velocity: Vector3) -> void:
	_test_motion_active = true
	_test_motion_velocity = world_velocity
	_set_locomotion_direction_from_world(world_velocity)
	_velocity = world_velocity
	if _player:
		_player.velocity = world_velocity

func clear_test_motion() -> void:
	_test_motion_active = false
	_test_motion_velocity = Vector3.ZERO
	_velocity.x = 0.0
	_velocity.z = 0.0
	if _player:
		_player.velocity.x = 0.0
		_player.velocity.z = 0.0


func clear_ai_motion() -> void:
	_ai_motion_active = false
	_ai_motion_velocity = Vector3.ZERO


## Supplies virtual movement input to the normal player locomotion path.
func set_ai_input(world_direction: Vector3, running: bool = false, sprinting: bool = false) -> void:
	_ai_input_active = true
	_ai_input_direction = world_direction
	_ai_input_running = running
	_ai_input_sprinting = sprinting


func clear_ai_input() -> void:
	_ai_input_active = false
	_ai_input_direction = Vector3.ZERO
	_ai_input_running = false
	_ai_input_sprinting = false
	clear_locomotion_state()


func _physics_process(delta: float) -> void:
	if not _player or not _config:
		return
	if not _player.is_alive or _player.is_ragdolled:
		clear_locomotion_state()
		_velocity = Vector3.ZERO
		_player.velocity = Vector3.ZERO
		return

	var ai_driving := _player.is_ai_player and _ai_input_active
	# An active prone roll can finish under a temporary control lock.
	if not _player.controllable and not ai_driving and not _prone_rolling:
		_process_uncontrolled_movement(delta)
		return
	_was_controllable = true
	_update_prone_roll(delta)

	var input_dir := _get_movement_input(ai_driving)
	var has_input := input_dir.length() > _config.input_dead_zone
	var view_basis := _camera_controller.get_view_basis() if _camera_controller else _player.global_basis
	if has_input:
		_locomotion_direction_world = (view_basis.x * input_dir.x + view_basis.z * input_dir.y).normalized()
	if get_locomotion_mode() == LocomotionMode.PRONE:
		_process_prone_movement(delta, input_dir, has_input, ai_driving)
		return

	_update_pace(input_dir, has_input, ai_driving)
	if _player.is_on_floor():
		_update_ground_velocity(delta, view_basis, has_input)
	else:
		_update_air_velocity(delta, input_dir, has_input)
	_try_jump(ai_driving)
	_update_vertical_velocity(delta, false)
	if not has_input and Vector2(_velocity.x, _velocity.z).length_squared() < VELOCITY_DEAD_ZONE_SQUARED:
		_velocity.x = 0.0
		_velocity.z = 0.0

	_apply_velocity()
	var on_floor := _player.is_on_floor()
	if on_floor and not _was_on_floor:
		landed.emit()
	_was_on_floor = on_floor
	_had_input = has_input


func _process_uncontrolled_movement(delta: float) -> void:
	if _was_controllable:
		clear_locomotion_state()
	_was_controllable = false
	_update_vertical_velocity(delta, true)
	if _player.is_ai_player and (_test_motion_active or _ai_motion_active):
		var requested := _test_motion_velocity if _test_motion_active else _ai_motion_velocity
		_velocity.x = requested.x
		_velocity.z = requested.z
	else:
		_move_horizontal_toward(Vector3.ZERO, _config.stop_brake_strength * delta)
	_apply_velocity()


func _get_movement_input(ai_driving: bool) -> Vector2:
	if ai_driving:
		var local_direction := _player.global_basis.inverse() * _ai_input_direction
		return Vector2(local_direction.x, local_direction.z)
	return Input.get_vector("move_left", "move_right", "move_forward", "move_backward")


func _update_prone_roll(delta: float) -> void:
	_prone_roll_cooldown = maxf(_prone_roll_cooldown - delta, 0.0)
	if not _prone_rolling:
		return
	_prone_roll_timer -= delta
	_prone_roll_motion_timer = maxf(_prone_roll_motion_timer - delta, 0.0)
	var animation := _player.animation_controller
	var finished := not animation.is_prone_roll_playing() if animation else _prone_roll_timer <= 0.0
	if not finished:
		return
	_prone_rolling = false
	_prone_roll_world_direction = Vector3.ZERO
	_prone_roll_cooldown = _config.prone_roll_cooldown
	_prone_roll_timer = 0.0
	_prone_roll_motion_timer = 0.0
	if animation and _player.stance_controller and _player.stance_controller.is_prone():
		animation.play_prone_idle()


func _update_ground_velocity(delta: float, view_basis: Basis, has_input: bool) -> void:
	if not has_input:
		_move_horizontal_toward(Vector3.ZERO, _config.stop_brake_strength * delta)
		_burst_timer = 0.0
		_gait_phase = 0.0
		return

	var direction := _locomotion_direction_world
	var speed := get_max_speed()
	if direction.dot(-view_basis.z) < _config.backward_dot_threshold:
		speed *= _config.backward_speed_ratio
	elif absf(direction.dot(view_basis.x)) > _config.lateral_dot_threshold:
		speed *= _config.lateral_speed_ratio

	var horizontal_velocity := Vector2(_velocity.x, _velocity.z)
	if horizontal_velocity.length_squared() > _config.turn_decel_min_speed * _config.turn_decel_min_speed:
		var alignment := horizontal_velocity.normalized().dot(Vector2(direction.x, direction.z))
		speed *= lerpf(1.0 - _config.turn_decel_factor, 1.0, (alignment + 1.0) * 0.5)

	if not _had_input:
		_burst_timer = _config.burst_duration
	_burst_timer = maxf(_burst_timer - delta, 0.0)
	if _config.burst_duration > 0.0:
		speed *= 1.0 + (_config.burst_strength - 1.0) * (_burst_timer / _config.burst_duration)

	var acceleration := _config.ground_acceleration
	if _turn_constraint_active:
		speed *= _turn_speed_ratio
		acceleration *= _turn_acceleration_ratio
	_move_horizontal_toward(direction * speed, acceleration * delta)
	_apply_gait_wave(delta)


func _apply_gait_wave(delta: float) -> void:
	var frequency := _config.gait_frequency_walk
	var amplitude := _config.gait_amplitude_walk
	match _pace:
		Pace.RUN:
			frequency = _config.gait_frequency_run
			amplitude = _config.gait_amplitude_run
		Pace.SPRINT:
			frequency = _config.gait_frequency_sprint
			amplitude = _config.gait_amplitude_sprint
	_gait_phase = fmod(_gait_phase + delta * frequency, 1.0)
	var direction := Vector2(_velocity.x, _velocity.z).normalized()
	var wave := direction * (sin(_gait_phase * TAU) * amplitude)
	_velocity.x += wave.x
	_velocity.z += wave.y


func _update_air_velocity(delta: float, input_dir: Vector2, has_input: bool) -> void:
	var target := Vector3.ZERO
	if has_input:
		var direction := _player.global_basis * Vector3(input_dir.x, 0.0, input_dir.y)
		target = direction.normalized() * _config.walk_speed
	var acceleration := _config.air_acceleration if target.length() > _config.air_input_threshold else _config.air_deceleration
	_move_horizontal_toward(target, acceleration * delta)


func _try_jump(ai_driving: bool) -> void:
	if ai_driving or not Input.is_action_just_pressed("jump") or not _player.is_on_floor():
		return
	if _player.health_system and not _player.health_system.can_jump():
		return
	_velocity.y = _config.jump_force
	jumped.emit()


func _update_vertical_velocity(delta: float, snap_on_floor: bool) -> void:
	if not _player.is_on_floor():
		_velocity.y -= _config.gravity * delta
	elif snap_on_floor or _velocity.y < 0.0:
		_velocity.y = _config.floor_snap_velocity


func _move_horizontal_toward(target: Vector3, step: float) -> void:
	_velocity.x = move_toward(_velocity.x, target.x, step)
	_velocity.z = move_toward(_velocity.z, target.z, step)


func _apply_velocity() -> void:
	_player.velocity = _velocity
	_player.move_and_slide()
	_velocity = _player.velocity


func _update_pace(input_dir: Vector2, has_input: bool, ai_driving: bool) -> void:
	var sprint_held := _ai_input_sprinting if ai_driving else Input.is_action_pressed("sprint")
	if not ai_driving and not sprint_held:
		_sprint_suppressed_until_release = false
	if not has_input or not _can_use_fast_pace():
		_set_pace(Pace.WALK)
	elif sprint_held and (ai_driving or not _sprint_suppressed_until_release) \
			and input_dir.y < -_config.input_dead_zone and _can_sprint():
		_enter_sprint()
	elif ai_driving and _ai_input_running and (not _player.stamina_system or _player.stamina_system.allows_run()):
		_set_pace(Pace.RUN)
	else:
		_set_pace(Pace.WALK)


func _can_use_fast_pace() -> bool:
	var stance := _player.stance_controller
	return not stance or maxf(stance.get_stance_value(), stance.get_stance_target()) <= FAST_MOVEMENT_STANCE_LIMIT


func _can_sprint() -> bool:
	if _player.health_system:
		return _player.health_system.can_sprint()
	return not _player.stamina_system or _player.stamina_system.allows_sprint()


func _enter_sprint() -> void:
	_set_pace(Pace.SPRINT)


func _exit_sprint() -> void:
	if is_sprinting():
		_set_pace(Pace.WALK)


func _set_pace(pace: Pace) -> void:
	if _pace == pace:
		return
	var previous := _pace
	_pace = pace
	match previous:
		Pace.RUN:
			stopped_running.emit()
		Pace.SPRINT:
			stopped_sprinting.emit()
	match _pace:
		Pace.RUN:
			started_running.emit()
		Pace.SPRINT:
			started_sprinting.emit()


func on_stamina_exhausted(stop_running: bool) -> void:
	if is_sprinting() or (stop_running and is_running()):
		_set_pace(Pace.WALK)


func clear_locomotion_state() -> void:
	cancel_prone_roll()
	_set_pace(Pace.WALK)
	_sprint_suppressed_until_release = false
	_burst_timer = 0.0
	_gait_phase = 0.0
	_had_input = false
	_ai_input_running = false
	_ai_input_sprinting = false


func apply_stance_value(value: float) -> void:
	if value > FAST_MOVEMENT_STANCE_LIMIT:
		_set_pace(Pace.WALK)


func _process_prone_movement(delta: float, input_dir: Vector2, has_input: bool, ai_driving: bool) -> void:
	_set_pace(Pace.WALK)
	if _player.stance_controller.is_prone_transitioning():
		input_dir = Vector2.ZERO
		has_input = false
	_update_vertical_velocity(delta, true)
	var basis: Basis = _camera_controller.get_view_basis() if _camera_controller else _player.global_basis
	var direction: Vector3 = (basis.x * input_dir.x + basis.z * input_dir.y).normalized() if has_input else Vector3.ZERO
	var side: bool = abs(input_dir.x) > abs(input_dir.y) and abs(input_dir.x) > _config.input_dead_zone
	if _is_prone_roll_combo_pressed(side, ai_driving) and not _prone_rolling and _prone_roll_cooldown <= 0.0:
		if not _player.stamina_system or _player.stamina_system.consume_prone_roll():
			if _player.turn_controller:
				_player.turn_controller.cancel_turn_and_blend()
			_prone_rolling = true
			_prone_roll_direction = sign(input_dir.x)
			var planar_right := basis.x
			planar_right.y = 0.0
			if planar_right.length_squared() < 0.000001:
				planar_right = _player.global_basis.x
				planar_right.y = 0.0
			_prone_roll_world_direction = planar_right.normalized() * _prone_roll_direction
			_prone_roll_duration = _config.prone_roll_duration
			if _player.animation_controller:
				var clip_length := _player.animation_controller.play_prone_roll(_prone_roll_direction < 0.0)
				if clip_length > 0.0:
					_prone_roll_duration = clip_length
			_prone_roll_timer = _prone_roll_duration
			_prone_roll_motion_timer = minf(_config.prone_roll_duration, _prone_roll_duration)
	var speed: float = 0.0
	var movement_direction := direction
	var should_move := has_input
	if _prone_rolling:
		if _prone_roll_motion_timer > 0.0:
			speed = _config.prone_roll_speed
			movement_direction = _prone_roll_world_direction
			should_move = not movement_direction.is_zero_approx()
		else:
			movement_direction = Vector3.ZERO
			should_move = false
	elif has_input:
		if side:
			speed = _config.prone_lateral_speed
		elif input_dir.y < 0.0:
			speed = _config.prone_forward_speed
		else:
			speed = _config.prone_backward_speed
	if should_move:
		_move_horizontal_toward(movement_direction * speed, _config.prone_roll_acceleration * delta)
	else:
		var brake_strength := _config.prone_roll_acceleration if _prone_rolling else _config.stop_brake_strength
		_move_horizontal_toward(Vector3.ZERO, brake_strength * delta)
	_apply_velocity()
	_had_input = has_input
	# Enter/exit clips own the skeleton until StanceController marks the
	# transition complete. Locomotion must not replace them frame-by-frame.
	var prone_turn_active := _player.turn_controller and _player.turn_controller.is_turning()
	if _player.animation_controller and not _prone_rolling \
			and not _player.stance_controller.is_prone_transitioning() \
			and not prone_turn_active:
		_player.animation_controller.update_prone_motion(input_dir, has_input)


func _is_prone_roll_combo_pressed(side: bool, ai_driving: bool) -> bool:
	if ai_driving or not side or not Input.is_action_pressed("jump"):
		return false
	# Accept both input orders: hold A/D then press Space, or hold Space then
	# press A/D. Requiring a fresh edge prevents held keys from chaining rolls.
	return Input.is_action_just_pressed("jump") \
		or Input.is_action_just_pressed("move_left") \
		or Input.is_action_just_pressed("move_right")
