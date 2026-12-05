class_name PlayerLeanController
extends RefCounted

const ANGLE_EPSILON := deg_to_rad(0.02)
const BONE_WEIGHTS := [0.55, 0.30, 0.15]
const CLEARANCE_RADII := [0.14, 0.18, 0.13, 0.13, 0.10]
const KeybindStore = preload("res://classes/services/keybind_store.gd")

var applied_angle := 0.0
var wall_limited := false
var eye_world_position := Vector3.ZERO

var _config: PlayerConfig
var _target_angle := 0.0
var _requested_angle := 0.0
var _angular_velocity := 0.0
var _hold_time := 0.0
var _hold_direction := 0
var _active_action := ""
var _roll_bones: Array[int] = []
var _probe_bones: Array[int] = []
var _probes: Array[PhysicsShapeQueryParameters3D] = []


func _init(config: PlayerConfig = null) -> void:
	_config = config if config else PlayerConfig.new()


func bind(skeleton: Skeleton3D, player: CharacterBody3D, config: SpineAimConfig, ik_config: IKRigConfig) -> void:
	reset()
	_roll_bones.clear()
	_probe_bones.clear()
	_probes.clear()
	for i in mini(config.bone_names.size(), BONE_WEIGHTS.size()):
		var bone := skeleton.find_bone(config.bone_names[i])
		if bone >= 0:
			_roll_bones.append(bone)
	var head := skeleton.find_bone(config.head_bone_name)
	if _roll_bones.is_empty() or head < 0:
		_roll_bones.clear()
		return
	var left_shoulder := skeleton.find_bone(ik_config.left_arm_bones[0]) if not ik_config.left_arm_bones.is_empty() else -1
	var right_shoulder := skeleton.find_bone(ik_config.right_arm_bones[0]) if not ik_config.right_arm_bones.is_empty() else -1
	_probe_bones.assign([head, _roll_bones[-1], left_shoulder, right_shoulder, head])
	for radius in CLEARANCE_RADII:
		var sphere := SphereShape3D.new()
		sphere.radius = radius
		var probe := PhysicsShapeQueryParameters3D.new()
		probe.shape = sphere
		probe.collision_mask = PhysicsLayers.WORLD
		probe.exclude = [player.get_rid()]
		_probes.append(probe)


func reset() -> void:
	_target_angle = 0.0
	_requested_angle = 0.0
	_angular_velocity = 0.0
	applied_angle = 0.0
	wall_limited = false
	_active_action = ""
	_hold_direction = 0
	_hold_time = 0.0


func handle_input(event: InputEvent) -> void:
	if not _active_action.is_empty() and KeybindStore.action_released_event(_active_action, event):
		if _hold_time < _config.lean_hold_threshold:
			var max_angle := deg_to_rad(_config.lean_max_angle_degrees)
			_target_angle = _hold_direction * max_angle if is_zero_approx(_target_angle) else 0.0
		_active_action = ""
		_hold_direction = 0
		return
	if not _active_action.is_empty() or event.is_echo():
		return
	if KeybindStore.action_pressed_event("lean_left", event):
		_active_action = "lean_left"
		_hold_direction = -1
	elif KeybindStore.action_pressed_event("lean_right", event):
		_active_action = "lean_right"
		_hold_direction = 1
	_hold_time = 0.0


func update(delta: float, enabled: bool) -> void:
	if not enabled:
		reset()
		return
	if _hold_direction != 0:
		var previous_hold := _hold_time
		_hold_time += delta
		var adjustment_time := _hold_time - maxf(previous_hold, _config.lean_hold_threshold)
		if adjustment_time > 0.0:
			_target_angle = move_toward(
				_target_angle,
				_hold_direction * deg_to_rad(_config.lean_max_angle_degrees),
				deg_to_rad(_config.lean_hold_speed_degrees) * adjustment_time
			)
	# Critically damped response with no overshoot. Start from the last safe pose
	# so a wall also eases the restart when clearance opens.
	var error := applied_angle - _target_angle
	var angular_response := _config.lean_angular_response
	var decay := exp(-angular_response * delta)
	var response := (_angular_velocity + angular_response * error) * delta
	var angle := _target_angle + (error + response) * decay
	_angular_velocity = (_angular_velocity - angular_response * response) * decay
	_requested_angle = clampf(angle, minf(applied_angle, _target_angle), maxf(applied_angle, _target_angle))
	if not is_equal_approx(_requested_angle, angle):
		_angular_velocity = 0.0
	if absf(_target_angle - _requested_angle) < ANGLE_EPSILON:
		_requested_angle = _target_angle
		_angular_velocity = 0.0


func apply_pose(skeleton: Skeleton3D, player: Node3D, eye_position: Callable,
		rotate_bone: Callable) -> void:
	applied_angle = 0.0
	wall_limited = false
	if _roll_bones.is_empty() or is_zero_approx(_requested_angle):
		return
	var space := player.get_world_3d().direct_space_state
	if space == null:
		return
	var axis := (skeleton.global_basis.orthonormalized().inverse() * -player.global_basis.z).normalized()
	var neutral: Array[Vector3] = []
	var rotations: Array[Quaternion] = []
	for i in _probe_bones.size():
		neutral.append(_get_probe_position(skeleton, eye_position, i))
	for bone in _roll_bones:
		rotations.append(skeleton.get_bone_pose_rotation(bone))

	# Retry the same animated pose at smaller angles when the full sweep hits.
	var candidate := _requested_angle
	_set_pose(skeleton, axis, candidate, rotations, rotate_bone)
	if not _is_clear(space, skeleton, eye_position, neutral):
		wall_limited = true
		_angular_velocity = 0.0
		var safe_fraction := 0.0
		var blocked_fraction := 1.0
		for attempt in 6:
			var fraction := (safe_fraction + blocked_fraction) * 0.5
			_set_pose(skeleton, axis, candidate * fraction, rotations, rotate_bone)
			if _is_clear(space, skeleton, eye_position, neutral):
				safe_fraction = fraction
			else:
				blocked_fraction = fraction
		candidate *= safe_fraction
		_set_pose(skeleton, axis, candidate, rotations, rotate_bone)
	applied_angle = candidate
	eye_world_position = _get_probe_position(skeleton, eye_position, _probe_bones.size() - 1)


func _set_pose(skeleton: Skeleton3D, axis: Vector3, angle: float,
		rotations: Array[Quaternion], rotate_bone: Callable) -> void:
	var weight_sum := 0.0
	for i in _roll_bones.size():
		skeleton.set_bone_pose_rotation(_roll_bones[i], rotations[i])
		weight_sum += BONE_WEIGHTS[i]
	for i in _roll_bones.size():
		rotate_bone.call(skeleton, _roll_bones[i], Quaternion(axis, angle * BONE_WEIGHTS[i] / weight_sum))


func _get_probe_position(skeleton: Skeleton3D, eye_position: Callable, index: int) -> Vector3:
	var bone := _probe_bones[index]
	if bone < 0:
		return Vector3.ZERO
	var pose := skeleton.global_transform * skeleton.get_bone_global_pose(bone)
	return eye_position.call(pose) if index == _probe_bones.size() - 1 else pose.origin


func _is_clear(space: PhysicsDirectSpaceState3D, skeleton: Skeleton3D,
		eye_position: Callable, neutral: Array[Vector3]) -> bool:
	for i in _probes.size():
		if _probe_bones[i] < 0:
			continue
		var from := neutral[i]
		var to := _get_probe_position(skeleton, eye_position, i)
		if from.distance_squared_to(to) < 0.00000001:
			continue
		var probe := _probes[i]
		probe.transform = Transform3D(Basis.IDENTITY, from)
		probe.motion = to - from
		var sweep := space.cast_motion(probe)
		if sweep.is_empty() or sweep[0] < 1.0:
			return false
		# A sweep ignores shapes already overlapping at its start.
		probe.transform.origin = to
		probe.motion = Vector3.ZERO
		if not space.intersect_shape(probe, 1).is_empty():
			return false
	return true
