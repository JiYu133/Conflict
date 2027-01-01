extends Node

const GrassSettings := preload("res://classes/map/grass_settings.gd")
const GROUP := &"grass_body_contacts"
const CORPSE_BONES := [
	&"mixamorig_Hips", &"mixamorig_Head",
	&"mixamorig_LeftUpLeg", &"mixamorig_LeftFoot",
	&"mixamorig_RightUpLeg", &"mixamorig_RightFoot",
]

@onready var player := get_parent() as BasePlayer

var _skeleton: Skeleton3D
var _bone_indices := PackedInt32Array()
var _physical_bones: Array[PhysicalBone3D] = []
var _physical_to_joint: Array[Transform3D] = []


func _ready() -> void:
	add_to_group(GROUP)


# Each capsule occupies two vec4s: its start and radius, then its end and pressure.
func append_capsules(target: PackedVector4Array, limit: int, settings: GrassSettings) -> void:
	var pressure := settings.player_pressure
	if not player.is_alive or player.is_ragdolled:
		pressure = settings.corpse_pressure
		if pressure <= 0.0 or _append_corpse_capsules(target, limit, settings):
			return
	if pressure <= 0.0:
		return

	var collision := player.collision_controller.get_collision_shape()
	if not is_instance_valid(collision) or collision.disabled or not collision.shape is CapsuleShape3D:
		return
	var capsule := collision.shape as CapsuleShape3D
	var pose := collision.get_global_transform_interpolated()
	var half_axis := pose.basis.y * maxf(capsule.height * 0.5 - capsule.radius, 0.0)
	var radius := capsule.radius * maxf(pose.basis.x.length(), pose.basis.z.length()) + settings.player_padding_m
	_append(target, pose.origin - half_axis, pose.origin + half_axis, radius, pressure)


func _append_corpse_capsules(target: PackedVector4Array, limit: int, settings: GrassSettings) -> bool:
	var skeleton := player.model_manager.skeleton
	if not is_instance_valid(skeleton):
		return false
	if skeleton != _skeleton:
		_cache_joints(skeleton)

	var body_pose := skeleton.get_global_transform_interpolated()
	var physics_active := player.ragdoll_system.current_phase == PlayerRagdollSystem.RagdollPhase.RAGDOLL_PHYSICS
	var first := target.size()
	for pair in 3:
		if target.size() >= limit * 2:
			break
		var start := pair * 2
		var end := start + 1
		if _bone_indices[start] >= 0 and _bone_indices[end] >= 0:
			var a := _joint_position(start, body_pose, physics_active)
			var b := _joint_position(end, body_pose, physics_active)
			var radius := settings.corpse_torso_radius_m if pair == 0 else settings.corpse_leg_radius_m
			_append(target, a, b, radius, settings.corpse_pressure)
	return target.size() > first


func _cache_joints(skeleton: Skeleton3D) -> void:
	_skeleton = skeleton
	_bone_indices.clear()
	_physical_bones.clear()
	_physical_to_joint.clear()
	for bone_name: StringName in CORPSE_BONES:
		var joint := skeleton.find_bone(bone_name)
		_bone_indices.append(joint)
		var ancestor := joint
		var physical: PhysicalBone3D
		while ancestor >= 0:
			physical = player.ragdoll_system.get_physical_bone(ancestor)
			if physical:
				break
			ancestor = skeleton.get_bone_parent(ancestor)
		_physical_bones.append(physical)
		var offset := Transform3D.IDENTITY
		if physical:
			var joint_from_ancestor := skeleton.get_bone_global_rest(ancestor).affine_inverse() * skeleton.get_bone_global_rest(joint)
			offset = physical.body_offset.affine_inverse() * joint_from_ancestor
		_physical_to_joint.append(offset)


func _joint_position(joint: int, body_pose: Transform3D, physics_active: bool) -> Vector3:
	var physical := _physical_bones[joint]
	# Skeleton modifiers can restore the animation pose after writing to the skin.
	if physics_active and is_instance_valid(physical):
		return (physical.get_global_transform_interpolated() * _physical_to_joint[joint]).origin
	return body_pose * _skeleton.get_bone_global_pose(_bone_indices[joint]).origin


func _append(target: PackedVector4Array, a: Vector3, b: Vector3, radius: float, pressure: float) -> void:
	target.append(Vector4(a.x, a.y, a.z, radius))
	target.append(Vector4(b.x, b.y, b.z, pressure))
