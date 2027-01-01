class_name PlayerLookController
extends Node

## Owns player view input separately from camera placement and body turning.

## Speed used to return the temporary free-look offset to zero after release.
const RETURN_SPEED := 9.0
const BODY_TURN_SENSITIVITY_RATIO := 0.8
const INCAPACITATED_YAW_LIMIT := PI / 6.0
const INCAPACITATED_PITCH_LIMIT := PI / 10.0
const INCAPACITATED_LOOK_RESPONSE := 11.0

var _player: BasePlayer
var _camera_config: CameraConfig
var _settings_service
var _mouse_sensitivity: float = 0.01
var _max_vertical_angle: float = PI * 0.45
var _base_yaw: float = 0.0
var _base_pitch: float = 0.0
var _free_yaw_offset: float = 0.0
var _free_pitch_offset: float = 0.0
var _free_look_active: bool = false
var _ai_look_started := false
var _ground_body_yaw: float = 0.0
var _tracking_ground_body_yaw: bool = false
var _incapacitated_look := Vector2.ZERO
var _incapacitated_look_target := Vector2.ZERO
var _look_consciousness := 1.0


func initialize(player: BasePlayer, camera_config: CameraConfig, settings_service) -> void:
	_player = player
	_camera_config = camera_config if camera_config else CameraConfig.new()
	_settings_service = settings_service
	_mouse_sensitivity = _camera_config.mouse_sensitivity
	_max_vertical_angle = _camera_config.max_vertical_angle
	_base_yaw = player.rotation.y if player else 0.0
	_base_pitch = 0.0
	_tracking_ground_body_yaw = false


func _input(event: InputEvent) -> void:
	if not is_instance_valid(_player) or _player.is_ai_player:
		return
	if not _player.controllable:
		if event is InputEventMouseMotion and _player.can_look_while_incapacitated():
			_apply_incapacitated_look_input(event.relative)
			get_viewport().set_input_as_handled()
		return
	if Input.get_mouse_mode() != Input.MOUSE_MODE_CAPTURED:
		return

	if event.is_action_pressed("free_look"):
		begin_free_look()
		return
	if event.is_action_released("free_look"):
		end_free_look()
		return
	if event is not InputEventMouseMotion:
		return

	var look_delta := _mouse_look_delta(event.relative)
	var input_yaw := look_delta.x
	var input_pitch := look_delta.y
	if _free_look_active:
		_free_yaw_offset += input_yaw
		_free_pitch_offset = clampf(
			_free_pitch_offset + input_pitch,
			-_max_vertical_angle - _base_pitch,
			_max_vertical_angle - _base_pitch
		)
		_clamp_free_yaw_to_body()
	else:
		_apply_look_input(input_yaw, input_pitch)


func _mouse_look_delta(relative: Vector2) -> Vector2:
	var multiplier := float(_settings_service.get_value("controls/sensitivity", 1.0)) if _settings_service else 1.0
	var invert_sign := -1.0 if _settings_service and bool(_settings_service.get_value("controls/invert_y", false)) else 1.0
	return -relative * Vector2(1.0, invert_sign) * (_mouse_sensitivity * multiplier)


func _apply_incapacitated_look_input(relative: Vector2) -> void:
	var sensitivity := lerpf(0.06, 0.4, _look_consciousness)
	var target := _incapacitated_look_target + _mouse_look_delta(relative) * sensitivity
	_incapacitated_look_target = Vector2(
		clampf(target.x, -INCAPACITATED_YAW_LIMIT, INCAPACITATED_YAW_LIMIT),
		clampf(target.y, -INCAPACITATED_PITCH_LIMIT, INCAPACITATED_PITCH_LIMIT)
	)


## Camera-local offset. The camera controller applies it to the current ragdoll head pose.
func get_incapacitated_look_basis(delta: float) -> Basis:
	if _player.health_system and _player.health_system.vitals:
		_look_consciousness = lerpf(_look_consciousness,
			_player.health_system.vitals.consciousness_level, 1.0 - exp(-8.0 * delta))
	if _player.can_look_while_incapacitated():
		_incapacitated_look = _incapacitated_look.lerp(
			_incapacitated_look_target, 1.0 - exp(-INCAPACITATED_LOOK_RESPONSE * delta))
	else:
		cancel_incapacitated_look_motion()
	return Basis(Vector3.UP, _incapacitated_look.x) * Basis(Vector3.RIGHT, _incapacitated_look.y)


func cancel_incapacitated_look_motion() -> void:
	_incapacitated_look_target = _incapacitated_look


func reset_incapacitated_look() -> void:
	_look_consciousness = 1.0
	_incapacitated_look = Vector2.ZERO
	_incapacitated_look_target = Vector2.ZERO


func steer_ai_view(yaw: float, pitch: float, max_step: float) -> void:
	if not _ai_look_started:
		_base_yaw = _player.rotation.y
		_ai_look_started = true
	var offset := Vector2(angle_difference(_base_yaw, yaw), pitch - _base_pitch)
	var input := offset.limit_length(max_step)
	_apply_look_input(input.x, input.y)


func _apply_look_input(yaw: float, pitch: float) -> void:
	_base_yaw = _apply_base_yaw_input(yaw)
	set_base_pitch(_base_pitch + pitch)


func _process(delta: float) -> void:
	if is_instance_valid(_player) and not _player.controllable:
		_free_look_active = false
	if _tracking_ground_body_yaw and not _uses_directed_ground_yaw():
		_tracking_ground_body_yaw = false
	if _free_look_active:
		_clamp_free_yaw_to_body()
		return
	_free_yaw_offset = move_toward(_free_yaw_offset, 0.0, RETURN_SPEED * delta)
	_free_pitch_offset = move_toward(_free_pitch_offset, 0.0, RETURN_SPEED * delta)
	if absf(_free_yaw_offset) < 0.0001:
		_free_yaw_offset = 0.0
	if absf(_free_pitch_offset) < 0.0001:
		_free_pitch_offset = 0.0


func _apply_base_yaw_input(input_yaw: float) -> float:
	if not is_instance_valid(_player):
		return _base_yaw + input_yaw
	var movement_config := _player.player_config.movement_config if _player.player_config else null
	if not movement_config:
		return _base_yaw + input_yaw
	var trigger := deg_to_rad(movement_config.turn_trigger_angle_degrees)
	if _uses_directed_ground_yaw():
		var offset := get_body_yaw_offset()
		# Convert through mouse space so only travel beyond the threshold is slowed,
		# even when a single input event crosses it in either direction.
		var normal_offset := clampf(offset, -trigger, trigger)
		var mouse_offset := normal_offset + (offset - normal_offset) / BODY_TURN_SENSITIVITY_RATIO + input_yaw
		var normal_result := clampf(mouse_offset, -trigger, trigger)
		var result := normal_result + (mouse_offset - normal_result) * BODY_TURN_SENSITIVITY_RATIO
		return _base_yaw + (result - offset)

	var prone := _player.stance_controller and _player.stance_controller.is_prone_or_transitioning()
	if not movement_config.turn_in_place_enabled:
		return _base_yaw + input_yaw
	var moving := _player.movement_controller and _player.movement_controller.has_horizontal_motion()
	if _player.is_on_floor() and moving and not prone:
		return _base_yaw + input_yaw
	var limit := deg_to_rad(movement_config.turn_view_limit_degrees)
	var ratio := 1.0
	if _player.is_on_floor():
		var body_offset := angle_difference(_player.rotation.y, _base_yaw)
		if absf(body_offset) > trigger:
			var t := inverse_lerp(trigger, maxf(limit * 2.0, limit + 0.001), absf(body_offset))
			ratio = lerpf(1.0, movement_config.turn_view_min_sensitivity_ratio, clampf(t, 0.0, 1.0))
	var desired_yaw := _base_yaw + input_yaw * ratio
	return _player.rotation.y + clampf(
		angle_difference(_player.rotation.y, desired_yaw), -limit, limit
	)


func _clamp_free_yaw_to_body() -> void:
	if not is_instance_valid(_player):
		return
	var movement_config := _player.player_config.movement_config if _player.player_config else null
	if not movement_config:
		return
	var limit := deg_to_rad(movement_config.turn_view_limit_degrees)
	var visual_yaw := _base_yaw + _free_yaw_offset
	var clamped_yaw := _player.rotation.y + clampf(
		angle_difference(_player.rotation.y, visual_yaw), -limit, limit
	)
	_free_yaw_offset = angle_difference(_base_yaw, clamped_yaw)


func is_free_look_active() -> bool:
	return _free_look_active


func begin_free_look() -> void:
	_free_look_active = true


func end_free_look() -> void:
	_free_look_active = false


func get_base_yaw() -> float:
	if is_instance_valid(_player) and _player.is_ai_player and not _ai_look_started:
		return _player.rotation.y
	return _base_yaw


func get_base_pitch() -> float:
	return _base_pitch


## Temporary pitch offset created by middle-button free observation.
## Consumers that drive weapons must use base pitch instead.
func get_free_pitch_offset() -> float:
	return _free_pitch_offset


## Temporary yaw offset created by middle-button free observation.
## This offset is visual-only and must not be used for weapon aiming.
func get_free_yaw_offset() -> float:
	return _free_yaw_offset


func get_view_yaw() -> float:
	return get_base_yaw() + _free_yaw_offset


func get_view_pitch() -> float:
	return clampf(_base_pitch + _free_pitch_offset, -_max_vertical_angle, _max_vertical_angle)


## Local upright ground turns preserve the accumulated direction across 180 degrees.
func get_body_yaw_offset() -> float:
	if not is_instance_valid(_player):
		return 0.0
	var body_yaw := _player.rotation.y
	var view_yaw := get_base_yaw()
	if not _uses_directed_ground_yaw():
		_tracking_ground_body_yaw = false
		return angle_difference(body_yaw, view_yaw)
	if not _tracking_ground_body_yaw:
		_ground_body_yaw = view_yaw - angle_difference(body_yaw, view_yaw)
		_tracking_ground_body_yaw = true
	else:
		# Only unwrap consecutive body samples. The view can cross a half-turn in one input event.
		_ground_body_yaw += angle_difference(_ground_body_yaw, body_yaw)
	return view_yaw - _ground_body_yaw


func _uses_directed_ground_yaw() -> bool:
	return is_instance_valid(_player) and not _player.is_ai_player and _player.controllable \
		and _player.is_on_floor() and _player.is_alive and not _player.is_ragdolled \
		and not (_player.stance_controller and _player.stance_controller.is_prone_or_transitioning())


func get_visual_body_yaw_offset() -> float:
	return angle_difference(_player.rotation.y, get_view_yaw()) if is_instance_valid(_player) else 0.0


func get_movement_basis() -> Basis:
	return Basis(Vector3.UP, get_base_yaw())


func set_base_yaw(value: float) -> void:
	_base_yaw = value
	_tracking_ground_body_yaw = false


func set_base_pitch(value: float) -> void:
	_base_pitch = clampf(value, -_max_vertical_angle, _max_vertical_angle)
