class_name SpineAimController
extends Node

## Defaults to the shared logger; callers may inject another LoggerService.
var _logger: LoggerService = GlobalLogger

const HEAD_MUZZLE_TARGET_DISTANCE: float = 1000.0

var _player: BasePlayer
var _camera_controller: PlayerCameraController
var _skeleton: Skeleton3D
var _config: SpineAimConfig
var _modifier: SpineAimModifier
var _current_pitch: float = 0.0
var _current_yaw: float = 0.0
var _current_free_pitch: float = 0.0
var _current_free_yaw: float = 0.0


func setup(
	skeleton: Skeleton3D,
	player: BasePlayer,
	camera_controller: PlayerCameraController,
	config: SpineAimConfig = null,
	post_aim_pose: Callable = Callable()
) -> void:
	_player = player
	_camera_controller = camera_controller
	_skeleton = skeleton
	_config = config if config else SpineAimConfig.new()
	_current_pitch = 0.0
	_current_free_pitch = 0.0
	_current_free_yaw = 0.0
	_current_yaw = 0.0
	if is_instance_valid(_modifier):
		_modifier.queue_free()
	_modifier = null

	if not is_instance_valid(_skeleton):
		_logger.warn("SpineAim", "未找到 Skeleton3D，脊柱视角旋转已禁用")
		return

	_modifier = SpineAimModifier.new()
	_modifier.name = "SpineAimModifier"
	_skeleton.add_child(_modifier)
	_modifier.setup(_player, _config)
	_modifier.post_aim_pose = post_aim_pose

	if _modifier.get_valid_bone_count() == 0:
		_logger.warn("SpineAim", "未找到配置中的脊柱骨骼，脊柱视角旋转已禁用")
	else:
		_logger.info("SpineAim", "脊柱视角旋转已启用，骨骼数=%d" % _modifier.get_valid_bone_count())


func process_aim(delta: float, enabled: bool = true) -> void:
	if not _modifier:
		return

	_modifier.apply_aim = enabled
	if not enabled:
		_current_pitch = 0.0
		_current_yaw = 0.0
		_current_free_pitch = 0.0
		_current_free_yaw = 0.0
		_modifier.pitch_radians = 0.0
		_modifier.yaw_radians = 0.0
		_modifier.free_pitch_radians = 0.0
		_modifier.free_yaw_radians = 0.0
		_modifier.head_target_valid = false
		return
	var base_pitch := 0.0
	var free_pitch := 0.0
	if is_instance_valid(_camera_controller):
		base_pitch = _camera_controller.get_base_vertical_angle()
		free_pitch = _camera_controller.get_free_pitch_offset()

	var min_pitch := -deg_to_rad(_config.max_look_down_degrees)
	var max_pitch := deg_to_rad(_config.max_look_up_degrees)
	var target_pitch := clampf(base_pitch, min_pitch, max_pitch) * _config.influence
	var blend := 1.0 - exp(-maxf(_config.response_speed, 0.0) * maxf(delta, 0.0))
	_current_pitch = lerpf(_current_pitch, target_pitch, blend)
	var target_yaw := 0.0
	var free_yaw := 0.0
	if is_instance_valid(_camera_controller):
		var max_yaw := deg_to_rad(_config.max_look_yaw_degrees)
		target_yaw = clampf(_camera_controller.get_body_yaw_offset(), -max_yaw, max_yaw) * _config.influence
		free_yaw = clampf(_camera_controller.get_free_yaw_offset(), -max_yaw, max_yaw)
	_current_yaw = lerpf(_current_yaw, target_yaw, blend)
	_current_free_pitch = lerpf(_current_free_pitch, clampf(free_pitch, min_pitch, max_pitch), blend)
	_current_free_yaw = lerpf(_current_free_yaw, free_yaw, blend)
	_modifier.pitch_radians = _current_pitch
	_modifier.yaw_radians = _current_yaw
	_modifier.free_pitch_radians = _current_free_pitch
	_modifier.free_yaw_radians = _current_free_yaw
	_update_head_muzzle_target()


func _update_head_muzzle_target() -> void:
	_modifier.head_target_valid = false
	if not is_instance_valid(_player) or not _player.weapon_manager:
		return
	var weapon := _player.weapon_manager.current_weapon
	if not is_instance_valid(weapon):
		return
	var muzzle_position := weapon.get_muzzle_position()
	var muzzle_direction := weapon.get_muzzle_direction()
	if not muzzle_position.is_finite() or not muzzle_direction.is_finite() \
			or muzzle_direction.is_zero_approx():
		return
	_modifier.head_target_world_position = muzzle_position \
			+ muzzle_direction.normalized() * HEAD_MUZZLE_TARGET_DISTANCE
	_modifier.head_target_valid = true


class SpineAimModifier extends SkeletonModifier3D:
	var apply_aim: bool = true
	var pitch_radians: float = 0.0
	var yaw_radians: float = 0.0
	var free_pitch_radians: float = 0.0
	var free_yaw_radians: float = 0.0
	var head_target_world_position: Vector3 = Vector3.ZERO
	var head_target_valid: bool = false
	var post_aim_pose: Callable

	var _player: BasePlayer
	var _bone_indices: Array[int] = []
	var _bone_weights: Array[float] = []
	var _free_look_bone_indices: Array[int] = []
	var _free_look_bone_weights: Array[float] = []
	var _head_bone_idx: int = -1
	var _head_to_view_basis: Basis = Basis.IDENTITY
	var _head_alignment_calibrated: bool = false


	func setup(player: BasePlayer, config: SpineAimConfig) -> void:
		_player = player
		var skeleton := get_skeleton()
		if not skeleton:
			return

		var body_data := _collect_bones(skeleton, config.bone_names, config.bone_weights)
		_bone_indices.assign(body_data["indices"])
		_bone_weights.assign(body_data["weights"])
		var free_data := _collect_bones(skeleton, config.free_look_bone_names, config.free_look_bone_weights)
		_free_look_bone_indices.assign(free_data["indices"])
		_free_look_bone_weights.assign(free_data["weights"])
		_head_bone_idx = skeleton.find_bone(config.head_bone_name)
		_head_alignment_calibrated = false


	func _collect_bones(skeleton: Skeleton3D, names: Array[String], weights: Array[float]) -> Dictionary:
		var indices: Array[int] = []
		var normalized_weights: Array[float] = []
		var weight_sum := 0.0
		for i in names.size():
			var bone_idx := skeleton.find_bone(names[i])
			if bone_idx == -1:
				continue
			var weight := weights[i] if i < weights.size() else 1.0
			weight = maxf(weight, 0.0)
			if weight <= 0.0:
				continue
			indices.append(bone_idx)
			normalized_weights.append(weight)
			weight_sum += weight
		if weight_sum > 0.0:
			for i in normalized_weights.size():
				normalized_weights[i] /= weight_sum
		return {"indices": indices, "weights": normalized_weights}


	func get_valid_bone_count() -> int:
		return _bone_indices.size() + _free_look_bone_indices.size()


	func _process_modification() -> void:
		if not apply_aim or not is_instance_valid(_player):
			return
		var skeleton := get_skeleton()
		if not skeleton:
			return
		if not _head_alignment_calibrated:
			_calibrate_head_view_basis(skeleton)

		# 视角俯仰围绕玩家世界空间的右轴旋转。转换到 Skeleton 空间后，
		# 即使模型根节点有 180 度朝向修正，抬头/低头方向仍保持正确。
		var skeleton_basis := skeleton.global_transform.basis.orthonormalized()
		var world_right := _player.global_transform.basis.orthonormalized().x
		var skeleton_right := (skeleton_basis.inverse() * world_right).normalized()
		var world_up := _player.global_transform.basis.orthonormalized().y
		var skeleton_up := (skeleton_basis.inverse() * world_up).normalized()

		for i in _bone_indices.size():
			_apply_global_rotation(
				skeleton,
				_bone_indices[i],
				Quaternion(skeleton_up, yaw_radians * _bone_weights[i]) * Quaternion(skeleton_right, pitch_radians * _bone_weights[i])
			)
		for i in _free_look_bone_indices.size():
			_apply_global_rotation(
				skeleton,
				_free_look_bone_indices[i],
				Quaternion(skeleton_up, free_yaw_radians * _free_look_bone_weights[i]) * Quaternion(skeleton_right, free_pitch_radians * _free_look_bone_weights[i])
			)
		_align_head_to_muzzle_target(skeleton)
		if post_aim_pose.is_valid():
			post_aim_pose.call(skeleton, _apply_global_rotation)


	func _calibrate_head_view_basis(skeleton: Skeleton3D) -> void:
		if _head_bone_idx < 0:
			return
		var skeleton_basis := skeleton.global_basis.orthonormalized()
		var head_basis := (
			skeleton_basis * skeleton.get_bone_global_pose(_head_bone_idx).basis
		).orthonormalized()
		var body_basis := _player.global_basis.orthonormalized()
		# Converts the imported head bone basis into the project's view basis.
		# It captures FBX/Mixamo axis differences without hard-coded Euler offsets.
		_head_to_view_basis = (head_basis.inverse() * body_basis).orthonormalized()
		_head_alignment_calibrated = true


	func _align_head_to_muzzle_target(skeleton: Skeleton3D) -> void:
		if not head_target_valid or not _head_alignment_calibrated or _head_bone_idx < 0:
			return
		var skeleton_basis := skeleton.global_basis.orthonormalized()
		var head_pose := skeleton.get_bone_global_pose(_head_bone_idx)
		var head_world_position := skeleton.global_transform * head_pose.origin
		var target_direction := head_target_world_position - head_world_position
		if not target_direction.is_finite() or target_direction.is_zero_approx():
			return
		target_direction = target_direction.normalized()
		var world_up := _player.global_basis.orthonormalized().y.normalized()
		if absf(target_direction.dot(world_up)) > 0.999:
			world_up = _player.global_basis.orthonormalized().z.normalized()
		var desired_view_basis := Basis.looking_at(target_direction, world_up).orthonormalized()
		var desired_head_basis := (
			desired_view_basis * _head_to_view_basis.inverse()
		).orthonormalized()
		var current_head_basis := (
			skeleton_basis * head_pose.basis
		).orthonormalized()
		var world_delta := Quaternion(desired_head_basis) * Quaternion(current_head_basis).inverse()
		var skeleton_rotation := Quaternion(skeleton_basis)
		var skeleton_delta := skeleton_rotation.inverse() * world_delta * skeleton_rotation
		_apply_global_rotation(skeleton, _head_bone_idx, skeleton_delta.normalized())


	func _apply_global_rotation(skeleton: Skeleton3D, bone_idx: int, global_extra: Quaternion) -> void:
		var parent_idx := skeleton.get_bone_parent(bone_idx)
		var parent_basis := Basis.IDENTITY
		if parent_idx != -1:
			parent_basis = skeleton.get_bone_global_pose(parent_idx).basis.orthonormalized()

		var parent_extra := Quaternion(parent_basis).inverse() * global_extra * Quaternion(parent_basis)
		var current_rotation := skeleton.get_bone_pose_rotation(bone_idx)
		# Godot 4 bone poses already include the rest orientation and are parent-relative.
		skeleton.set_bone_pose_rotation(bone_idx, (parent_extra * current_rotation).normalized())
