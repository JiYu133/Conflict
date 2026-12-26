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


func process_aim(delta: float, enabled: bool = true, aim_weight: float = 1.0) -> void:
	if not _modifier:
		return

	_modifier.apply_aim = enabled
	_modifier.aim_weight = aim_weight
	if not enabled:
		_current_pitch = 0.0
		_current_yaw = 0.0
		_current_free_pitch = 0.0
		_current_free_yaw = 0.0
		_modifier.pitch_radians = 0.0
		_modifier.yaw_radians = 0.0
		_modifier.free_pitch_radians = 0.0
		_modifier.free_yaw_radians = 0.0
		_modifier.ads_blend = 0.0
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
		var aim_limit := max_yaw
		if not _player.is_ai_player and _player.is_on_floor() and _player.movement_controller.has_horizontal_motion():
			aim_limit = minf(aim_limit, deg_to_rad(_config.moving_max_look_yaw_degrees))
		target_yaw = clampf(_camera_controller.get_body_yaw_offset(), -aim_limit, aim_limit) * _config.influence
		free_yaw = clampf(_camera_controller.get_free_yaw_offset(), -max_yaw, max_yaw)
	_current_yaw = lerpf(_current_yaw, target_yaw, blend)
	_current_free_pitch = lerpf(_current_free_pitch, clampf(free_pitch, min_pitch, max_pitch), blend)
	_current_free_yaw = lerpf(_current_free_yaw, free_yaw, blend)
	_modifier.pitch_radians = _current_pitch * aim_weight
	_modifier.yaw_radians = _current_yaw * aim_weight
	_modifier.free_pitch_radians = _current_free_pitch
	_modifier.free_yaw_radians = _current_free_yaw
	if is_instance_valid(_camera_controller):
		_modifier.ads_blend = _camera_controller.get_ads_blend() * aim_weight
		_modifier.aim_yaw = _camera_controller.get_base_view_yaw()
		_modifier.aim_pitch = base_pitch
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
	var aim_weight: float = 1.0
	var pitch_radians: float = 0.0
	var yaw_radians: float = 0.0
	var free_pitch_radians: float = 0.0
	var free_yaw_radians: float = 0.0
	var ads_blend: float = 0.0
	var aim_yaw: float = 0.0
	var aim_pitch: float = 0.0
	var head_target_world_position: Vector3 = Vector3.ZERO
	var head_target_valid: bool = false
	var post_aim_pose: Callable

	var _player: BasePlayer
	var _config: SpineAimConfig
	var _bone_indices: Array[int] = []
	var _bone_weights: Array[float] = []
	var _free_look_bone_indices: Array[int] = []
	var _free_look_bone_weights: Array[float] = []
	var _head_bone_idx: int = -1
	var _head_yaw_reference_idx: int = -1
	var _head_rest_to_view := Basis.IDENTITY
	var _reference_rest_to_view := Basis.IDENTITY
	var _ads_chest_bone_idx: int = -1
	var _ads_shoulder_bone_idx: int = -1
	var _head_to_view_basis: Basis = Basis.IDENTITY
	var _head_alignment_calibrated: bool = false


	func setup(player: BasePlayer, config: SpineAimConfig) -> void:
		_player = player
		_config = config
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
		_setup_head_yaw_reference(skeleton)
		_ads_chest_bone_idx = skeleton.find_bone(config.ads_chest_bone_name)
		_ads_shoulder_bone_idx = skeleton.find_bone(config.ads_shoulder_bone_name)
		_head_alignment_calibrated = false


	func _setup_head_yaw_reference(skeleton: Skeleton3D) -> void:
		if _head_bone_idx < 0:
			return
		_head_yaw_reference_idx = skeleton.find_bone(_config.head_yaw_reference_bone_name)
		if _head_yaw_reference_idx < 0 or _head_yaw_reference_idx == _head_bone_idx:
			_head_yaw_reference_idx = skeleton.get_bone_parent(_head_bone_idx)
		if _head_yaw_reference_idx < 0:
			return
		# Express both imported rest orientations in the same forward/up frame.
		var skeleton_view := skeleton.global_basis.orthonormalized().inverse() * _player.global_basis.orthonormalized()
		var head_rest := skeleton.get_bone_global_rest(_head_bone_idx).basis.orthonormalized()
		var reference_rest := skeleton.get_bone_global_rest(_head_yaw_reference_idx).basis.orthonormalized()
		_head_rest_to_view = head_rest.inverse() * skeleton_view
		_reference_rest_to_view = reference_rest.inverse() * skeleton_view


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
		if ads_blend > 0.0:
			_apply_ads_posture(skeleton)
		_align_head_view(skeleton)
		if post_aim_pose.is_valid():
			post_aim_pose.call(skeleton, _apply_global_rotation)
		var has_free_look := not is_zero_approx(free_yaw_radians) or not is_zero_approx(free_pitch_radians)
		if has_free_look:
			for i in _free_look_bone_indices.size():
				var weight := _free_look_bone_weights[i]
				_apply_global_rotation(skeleton, _free_look_bone_indices[i],
					Quaternion(skeleton_up, free_yaw_radians * weight) * Quaternion(skeleton_right, free_pitch_radians * weight))
		if not _player.is_ai_player and (aim_weight > 0.0 or has_free_look):
			_limit_head_yaw(skeleton)


	func _limit_head_yaw(skeleton: Skeleton3D) -> void:
		if _head_yaw_reference_idx < 0:
			return
		var head_basis := skeleton.get_bone_global_pose(_head_bone_idx).basis.orthonormalized()
		var reference_basis := skeleton.get_bone_global_pose(_head_yaw_reference_idx).basis.orthonormalized()
		var head_view := head_basis * _head_rest_to_view
		var reference_view := reference_basis * _reference_rest_to_view
		var relative_forward := reference_view.inverse() * (-head_view.z)
		if Vector2(relative_forward.x, relative_forward.z).length_squared() < 0.000001:
			return
		var yaw := atan2(-relative_forward.x, -relative_forward.z)
		var normal_limit := deg_to_rad(_config.max_head_yaw_degrees)
		var free_limit := deg_to_rad(_config.max_free_look_head_yaw_degrees)
		# As the free-look offset returns to zero, its extra yaw range fades with it.
		var limit := minf(normal_limit + absf(free_yaw_radians), maxf(normal_limit, free_limit))
		var correction := clampf(yaw, -limit, limit) - yaw
		if not is_zero_approx(correction):
			_apply_global_rotation(skeleton, _head_bone_idx, Quaternion(reference_view.y.normalized(), correction))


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


	func _apply_ads_posture(skeleton: Skeleton3D) -> void:
		var aim_frame := Basis(Vector3.UP, aim_yaw)
		var skeleton_inverse := skeleton.global_basis.orthonormalized().inverse()
		var right := skeleton_inverse * aim_frame.x
		if _ads_chest_bone_idx >= 0:
			_apply_global_rotation(skeleton, _ads_chest_bone_idx,
				Quaternion(right, -deg_to_rad(_config.ads_chest_lean_degrees) * ads_blend))
		if _ads_shoulder_bone_idx >= 0:
			_apply_global_rotation(skeleton, _ads_shoulder_bone_idx,
				Quaternion(right, deg_to_rad(_config.ads_shoulder_raise_degrees) * ads_blend))
		if _head_bone_idx >= 0:
			var head_offset := skeleton.global_basis.inverse() * (aim_frame * _config.ads_head_offset) * ads_blend
			var head_pose := skeleton.get_bone_global_pose(_head_bone_idx)
			head_pose.origin += head_offset
			skeleton.set_bone_global_pose(_head_bone_idx, head_pose)


	func _align_head_view(skeleton: Skeleton3D) -> void:
		if aim_weight <= 0.0 or not head_target_valid or not _head_alignment_calibrated or _head_bone_idx < 0:
			return
		var skeleton_basis := skeleton.global_basis.orthonormalized()
		var head_pose := skeleton.get_bone_global_pose(_head_bone_idx)
		var head_world_position := skeleton.global_transform * head_pose.origin
		var target_direction := head_target_world_position - head_world_position
		if not target_direction.is_finite() or target_direction.is_zero_approx():
			return
		target_direction = target_direction.normalized()
		if ads_blend > 0.0:
			var aim_direction := -Basis.from_euler(Vector3(aim_pitch, aim_yaw, 0.0)).z
			target_direction = target_direction.slerp(aim_direction, ads_blend).normalized()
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
		_apply_global_rotation(skeleton, _head_bone_idx, Quaternion.IDENTITY.slerp(skeleton_delta.normalized(), aim_weight))


	func _apply_global_rotation(skeleton: Skeleton3D, bone_idx: int, global_extra: Quaternion) -> void:
		var parent_idx := skeleton.get_bone_parent(bone_idx)
		var parent_basis := Basis.IDENTITY
		if parent_idx != -1:
			parent_basis = skeleton.get_bone_global_pose(parent_idx).basis.orthonormalized()

		var parent_extra := Quaternion(parent_basis).inverse() * global_extra * Quaternion(parent_basis)
		var current_rotation := skeleton.get_bone_pose_rotation(bone_idx)
		# Godot 4 bone poses already include the rest orientation and are parent-relative.
		skeleton.set_bone_pose_rotation(bone_idx, (parent_extra * current_rotation).normalized())
