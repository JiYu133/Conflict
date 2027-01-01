class_name PlayerRagdollSystem
extends Node

## 管理预制物理骨骼，以及死亡动画与正常姿态之间的切换。

# 信号 ────────────────────────────────────────────────────────
signal ragdoll_enabled
## 布娃娃死亡流程已启动（含死亡动画阶段）

signal ragdoll_disabled
## 布娃娃物理已停止，动画系统已恢复

signal death_animation_started(anim_name: String)
## 死亡动画开始播放，参数为动画路径

signal ragdoll_physics_started
## 死亡动画过渡结束，物理骨骼模拟已启动

# 公开枚举 ────────────────────────────────────────────────────

## 死亡类型，决定播放哪个死亡动画及冲击力方向与大小
enum DeathType {
	FRONT,                  ## 正面死亡
	BACK,                   ## 背面死亡
	RIGHT,                  ## 右侧死亡
	FRONT_HEADSHOT,         ## 正面爆头
	BACK_HEADSHOT,          ## 背面爆头
	CROUCHING_HEADSHOT,    ## 蹲姿爆头
	EXPLOSION,             ## 爆炸
	GENERIC,               ## 通用（默认正面）
}

## 布娃娃阶段，控制死亡流程各阶段的状态
enum RagdollPhase {
	INACTIVE,              ## 未激活
	DEATH_ANIMATION,       ## 正在播放死亡动画
	RAGDOLL_PHYSICS,       ## 物理模拟已启动
}

enum RescueStage { NONE, APPROACHING, TREATING, DRAGGING, INTERRUPTED }

# 公开属性 ────────────────────────────────────────────────────

## 布娃娃是否处于激活状态（只读）
var is_active: bool:
	get: return _current_phase != RagdollPhase.INACTIVE

## 当前阶段（只读）
var current_phase: RagdollPhase:
	get: return _current_phase

# 私有变量 ────────────────────────────────────────────────────

var _current_phase: RagdollPhase = RagdollPhase.INACTIVE
var _skeleton: Skeleton3D
var _physical_simulator: PhysicalBoneSimulator3D
var _animator: AnimationPlayer
var _animation_tree: AnimationTree
var _config: RagdollConfig
var _weapon_mount: Node3D  # 死亡时需要隐藏的武器挂载点
var _first_person: bool
var _hidden_mesh_layers: Dictionary[MeshInstance3D, int] = {}
var _hidden_weapon_mount: Node3D
var _weapon_was_visible: bool
var _animator_was_active: bool
var _animation_tree_was_active: bool
var _playing_death_animation: bool
var _activation_generation: int = 0

## 场景预制的物理骨骼列表。每项存储 {"bone": PhysicalBone3D, "bone_idx": int}
var _physical_bone_entries: Array = []
var _rescue_anchor: PhysicalBone3D
var _ragdoll_mass := 0.0
var _rescuer: BasePlayer
var _rescue_stage := RescueStage.NONE
var _was_pulled := false

## 死亡动画到物理阶段的倒计时（秒）
var _death_anim_timer: float = 0.0

## 待施加的冲击方向（物理阶段启动时使用）
var _pending_impact_direction: Vector3 = Vector3.ZERO

## 最后一次命中的动能（J）；由 HealthSystem 传入，布娃娃系统不读取武器
var _pending_impact_energy_j: float = 0.0

## 最后一次命中的弹头/等效质量（kg）
var _pending_impact_mass_kg: float = 0.0

## 最后一次命中的通用伤害类型
var _pending_impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET
var _pending_impact_impulse: Dictionary = {}

## CharacterBody3D 在死亡瞬间的世界速度；用于保留移动中的尸体惯性。
var _pending_inherited_velocity: Vector3 = Vector3.ZERO

## 待施加冲击的死亡类型
var _pending_death_type: DeathType = DeathType.GENERIC

## 布娃娃激活前保存的骨骼全局变换（用于复活恢复）
var _saved_bone_poses: Dictionary = {}  # int (bone_idx) → Transform3D

## 可选的力提供者。设置后，命中致死时优先采用力系统缓存的方向与冲量，
## 保证“存活姿态受力”与“死亡倒下受力”同源。为空时完全回退到
## 现有的 energy→impulse 路径，控制台 die()/失血死亡行为不变。
var _force_provider: ForceReceiver = null

# 动画路径映射 ────────────────────────────────────────────────

## DeathType → AnimationPlayer 动画路径
const DEATH_ANIM_PATHS := {
	DeathType.FRONT:              "death_front/mixamo_com",
	DeathType.BACK:               "death_back/mixamo_com",
	DeathType.RIGHT:              "death_right/mixamo_com",
	DeathType.FRONT_HEADSHOT:     "death_front_headshot/mixamo_com",
	DeathType.BACK_HEADSHOT:      "death_back_headshot/mixamo_com",
	DeathType.CROUCHING_HEADSHOT: "death_crouching_headshot/mixamo_com",
	DeathType.EXPLOSION:          "death_front/mixamo_com",
	DeathType.GENERIC:            "death_front/mixamo_com",
}

# 生命周期 ───────────────────────────────────────────────────

func _process(delta: float) -> void:
	if _current_phase != RagdollPhase.DEATH_ANIMATION:
		return

	_death_anim_timer -= delta
	if _death_anim_timer <= 0.0:
		_start_physics_phase()

# 初始化 ────────────────────────────────────────────────────

## 初始化布娃娃系统
## skeleton:      模型中的 Skeleton3D，用于查找预制物理骨骼和启动模拟
## animator:      模型中的 AnimationPlayer，用于播放死亡动画
## animation_tree:模型中的 AnimationTree，启用布娃娃时需要关闭
## config:        布娃娃配置资源，为 null 时使用代码默认值
## weapon_mount:  武器挂载点，死亡时隐藏、复活时恢复
func initialize(
	skeleton: Skeleton3D,
	animator: AnimationPlayer = null,
	animation_tree: AnimationTree = null,
	config: RagdollConfig = null,
	weapon_mount: Node3D = null,
	first_person: bool = true
) -> void:
	_reset_skeleton_state()
	_skeleton = skeleton
	_animator = animator
	_animation_tree = animation_tree
	_config = config if config else RagdollConfig.new()
	_weapon_mount = weapon_mount
	_first_person = first_person
	if not is_instance_valid(_skeleton):
		GlobalLogger.warn("RagdollSystem", "Initialized without skeleton; ragdoll disabled.")
		return
	_prepare_authored_physics_bones()


func _reset_skeleton_state() -> void:
	_cancel_activation()
	_physical_simulator = null
	_rescue_anchor = null
	_ragdoll_mass = 0.0
	_physical_bone_entries.clear()


## 只使用角色场景中预制的物理骨骼。关节、碰撞形状和骨骼范围由场景资产控制，
## 代码不再创建第二套 PhysicalBone3D。
func _prepare_authored_physics_bones() -> void:
	var simulators := _find_authored_nodes(_skeleton, "PhysicalBoneSimulator3D")
	for node in simulators:
		var simulator := node as PhysicalBoneSimulator3D
		if simulator.is_simulating_physics():
			simulator.physical_bones_stop_simulation()

	if simulators.size() != 1:
		GlobalLogger.error("RagdollSystem", "Expected one authored PhysicalBoneSimulator3D, found %d." % simulators.size())
		return

	_physical_simulator = simulators[0] as PhysicalBoneSimulator3D
	for node in _find_authored_nodes(_physical_simulator, "PhysicalBone3D"):
		var bone := node as PhysicalBone3D
		# A stopped simulator can still expose its authored body to queries.
		bone.collision_layer = PhysicsLayers.NONE
		bone.collision_mask = PhysicsLayers.NONE
		var bone_idx := _skeleton.find_bone(bone.bone_name)
		if bone_idx < 0:
			continue
		bone.collision_priority = 5.0
		bone.mass = maxf(_config.mass, 0.1)
		_ragdoll_mass += bone.mass
		bone.linear_damp = maxf(_config.linear_damping, 0.0)
		bone.angular_damp = maxf(_config.angular_damping, 0.0)
		_physical_bone_entries.append({
			"bone": bone,
			"bone_idx": bone_idx,
			"physical_parent_idx": _skeleton.get_bone_parent(bone_idx),
		})
		var bone_name := String(bone.bone_name).to_lower()
		if "hips" in bone_name or "pelvis" in bone_name:
			_rescue_anchor = bone

	if _physical_bone_entries.is_empty():
		GlobalLogger.error("RagdollSystem", "Authored simulator has no physical bones bound to the skeleton.")
		_physical_simulator = null
		return
	_physical_simulator.active = true
	_configure_self_collision_exceptions()
	GlobalLogger.info("RagdollSystem", "Using authored simulator '%s' (%d bound physical bones)." % [
		_physical_simulator.name, _physical_bone_entries.size(),
	])


## Skeleton3D can also expose an engine-managed simulator through find_children().
func _find_authored_nodes(root: Node, type: String) -> Array[Node]:
	var result: Array[Node] = []
	for child in root.get_children():
		if child.is_class(type):
			result.append(child)
		result.append_array(_find_authored_nodes(child, type))
	return result


## 设置武器挂载点（死亡时隐藏、复活时恢复）
## 挂载点在 initialize() 之后才由 BasePlayer 查找到，因此单独提供设置入口
func set_weapon_mount(weapon_mount: Node3D) -> void:
	_weapon_mount = weapon_mount


## 设置可选的力提供者（ForceReceiver）。命中致死时布娃娃会优先消费
## 其中缓存的冲量，使死亡倒下方向与生前受击反馈同源。
func set_force_provider(provider: ForceReceiver) -> void:
	_force_provider = provider


func get_physical_bone(bone_index: int) -> PhysicalBone3D:
	for entry in _physical_bone_entries:
		if entry["bone_idx"] == bone_index and is_instance_valid(entry["bone"]):
			return entry["bone"] as PhysicalBone3D
	return null


func get_rescue_anchor() -> PhysicalBone3D:
	if _current_phase == RagdollPhase.RAGDOLL_PHYSICS and is_instance_valid(_rescue_anchor) \
			and _rescue_anchor.is_inside_tree() and _rescue_anchor.is_simulating_physics():
		return _rescue_anchor
	return null


func get_rescue_owner() -> BasePlayer:
	var casualty := get_parent() as BasePlayer
	if get_rescue_anchor() and casualty and casualty.is_inside_tree() \
			and casualty.is_alive and not casualty.is_queued_for_deletion() \
			and is_instance_valid(_rescuer) and _rescuer.is_inside_tree() \
			and not _rescuer.is_queued_for_deletion() and _rescuer.can_act_physically() \
			and _rescuer.faction == casualty.faction:
		return _rescuer
	return null


## Patient-side presentation state. An interruption stays visible until the
## next claim or the end of this incapacitation.
func get_rescue_stage() -> RescueStage:
	var casualty := get_parent() as BasePlayer
	if not get_rescue_anchor() or not casualty or not casualty.is_alive or casualty.is_queued_for_deletion():
		return RescueStage.NONE
	if _rescue_stage != RescueStage.NONE and not get_rescue_owner():
		return RescueStage.INTERRUPTED
	return _rescue_stage


func claim_rescue(rescuer: BasePlayer) -> bool:
	if not is_instance_valid(rescuer):
		return false
	var current_rescuer := get_rescue_owner()
	if current_rescuer:
		return current_rescuer == rescuer
	_rescuer = rescuer
	if get_rescue_owner() == rescuer:
		_set_rescue_stage(RescueStage.APPROACHING)
		return true
	_rescuer = null
	return false


func release_rescue(rescuer: BasePlayer, interrupted: bool) -> void:
	if _rescuer == rescuer:
		_rescuer = null
		_set_rescue_stage(RescueStage.INTERRUPTED if interrupted else RescueStage.NONE)


func set_active_rescue_stage(rescuer: BasePlayer, stage: RescueStage) -> void:
	if is_instance_valid(rescuer) and get_rescue_owner() == rescuer:
		_set_rescue_stage(stage)


func get_drag_rescuer() -> BasePlayer:
	return get_rescue_owner() if _rescue_stage == RescueStage.DRAGGING else null


func _set_rescue_stage(stage: RescueStage) -> void:
	var drag_changed := (_rescue_stage == RescueStage.DRAGGING) != (stage == RescueStage.DRAGGING)
	_rescue_stage = stage
	var casualty := get_parent() as BasePlayer
	if drag_changed and is_instance_valid(casualty):
		casualty.set_rescue_dragged(stage == RescueStage.DRAGGING)


func pull_rescue_anchor(rescuer: BasePlayer, direction: Vector3, speed: float, max_acceleration: float, delta: float) -> void:
	if not is_instance_valid(rescuer) or get_drag_rescuer() != rescuer:
		return
	var speed_deficit := speed - _rescue_anchor.linear_velocity.dot(direction)
	if speed_deficit <= 0.0:
		return
	# The anchor pulls the whole rig. Scale for its mass and cap the
	# instantaneous speed change on the one bone receiving the impulse.
	var impulse := minf(_ragdoll_mass * max_acceleration * delta, _rescue_anchor.mass * speed_deficit)
	_rescue_anchor.apply_central_impulse(direction * impulse)
	_was_pulled = true


## Cast below the live body position and return the world hit, if any.
func get_rescue_ground_hit() -> Dictionary:
	var casualty := get_parent() as BasePlayer
	if not is_instance_valid(casualty) or not casualty.is_inside_tree():
		return {}
	var anchor := get_rescue_anchor()
	var position := anchor.global_position if anchor else casualty.global_position
	var query := PhysicsRayQueryParameters3D.create(
		position + Vector3.UP * 0.25, position + Vector3.DOWN * 1.5, PhysicsLayers.WORLD)
	return casualty.get_world_3d().direct_space_state.intersect_ray(query)


## Reattach the recovered capsule above the dragged pelvis where it has room.
## Called before locomotion restores collision. The simulated bones are pulled by impulses.
func place_actor_for_medical_recovery(actor: BasePlayer) -> void:
	var anchor := get_rescue_anchor()
	if not _was_pulled or not anchor or not actor.collision_controller:
		return
	var shape_node := actor.collision_controller.get_collision_shape()
	if not shape_node or not shape_node.shape:
		return
	var space := actor.get_world_3d().direct_space_state
	var floor_hit := get_rescue_ground_hit()
	if floor_hit.is_empty():
		return
	var ground: Vector3 = floor_hit["position"]
	var destination := ground + Vector3.UP * (0.06 - actor.collision_controller.get_floor_contact_y())
	var clearance := PhysicsShapeQueryParameters3D.new()
	clearance.shape = shape_node.shape
	clearance.transform = shape_node.global_transform.translated(destination - actor.global_position)
	clearance.collision_mask = PhysicsLayers.PLAYER_MOVEMENT
	clearance.exclude = [actor.get_rid()]
	if space.intersect_shape(clearance, 1).is_empty():
		# Disable the simulator before moving the character transform so that
		# repositioning the locomotion capsule never moves simulated joints.
		disable()
		actor.global_position = destination

# 公开方法 ──────────────────────────────────────────────────

## 从物理回调请求启动。disable() 和 initialize() 会取消尚未执行的请求。
func enable_deferred(
	death_type: DeathType = DeathType.GENERIC,
	impact_direction: Vector3 = Vector3.ZERO,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET,
	inherited_velocity: Vector3 = Vector3.ZERO,
	play_death_animation: bool = true
) -> void:
	if is_active:
		return
	var impulse := _consume_pending_impulse()
	_activation_generation += 1
	var generation := _activation_generation
	var start := func() -> void:
		if generation == _activation_generation and is_inside_tree() and not is_queued_for_deletion():
			_begin_activation(death_type, impact_direction, impact_energy_j, impact_mass_kg, impact_damage_type,
				inherited_velocity, play_death_animation, impulse)
	start.call_deferred()


## 启动死亡流程
## 依序执行：保存当前骨骼姿态 → 播放死亡动画 → 等待过渡时间 → 启动物理模拟
## death_type:       死亡类型，决定动画选择和冲击力默认方向
## impact_direction: 冲击方向（世界空间），Vector3.ZERO 时使用类型对应的默认方向
## impact_energy_j / impact_mass_kg: 通用命中物理数据，不依赖武器实现。
func enable(
	death_type: DeathType = DeathType.GENERIC,
	impact_direction: Vector3 = Vector3.ZERO,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET,
	inherited_velocity: Vector3 = Vector3.ZERO
) -> void:
	if is_active:
		return
	_begin_activation(death_type, impact_direction, impact_energy_j, impact_mass_kg, impact_damage_type,
		inherited_velocity, true, _consume_pending_impulse())


func _begin_activation(
	death_type: DeathType,
	impact_direction: Vector3,
	impact_energy_j: float,
	impact_mass_kg: float,
	impact_damage_type: MedicalEnums.DamageType,
	inherited_velocity: Vector3,
	play_death_animation: bool,
	impulse: Dictionary
) -> void:
	if is_active or not is_instance_valid(_skeleton):
		return

	if not is_instance_valid(_physical_simulator):
		GlobalLogger.error("RagdollSystem", "Cannot start ragdoll without authored PhysicalBoneSimulator3D.")
		return

	_activation_generation += 1
	var generation := _activation_generation
	_current_phase = RagdollPhase.DEATH_ANIMATION

	# 清除 IK 留下的持久覆盖，再保存动画阶段的姿态。
	_skeleton.clear_bones_global_pose_override()
	_save_bone_poses()

	_animator_was_active = is_instance_valid(_animator) and _animator.active
	_animation_tree_was_active = is_instance_valid(_animation_tree) and _animation_tree.active
	if is_instance_valid(_animation_tree):
		_animation_tree.active = false

	_pending_impact_direction = impact_direction
	_pending_impact_energy_j = maxf(impact_energy_j, 0.0)
	_pending_impact_mass_kg = maxf(impact_mass_kg, 0.0)
	_pending_impact_damage_type = impact_damage_type
	_pending_impact_impulse = impulse
	_pending_inherited_velocity = inherited_velocity
	_pending_death_type = death_type
	var death_anim := _play_death_animation(death_type) if play_death_animation else ""
	if not death_anim.is_empty():
		_death_anim_timer = _config.death_anim_to_ragdoll_time
		set_process(true)
		death_animation_started.emit(death_anim)
	else:
		_start_physics_phase()

	if generation == _activation_generation:
		ragdoll_enabled.emit()


func _play_death_animation(death_type: DeathType) -> String:
	if not _config.play_death_animation or not is_instance_valid(_animator):
		return ""
	var death_anim := _select_death_animation(death_type)
	if not _animator.has_animation(death_anim):
		GlobalLogger.warn("RagdollSystem", "Death animation not found: %s, entering physics directly." % death_anim)
		return ""
	_animator.stop()
	_animator.active = true
	_animator.play(death_anim)
	_playing_death_animation = true
	return death_anim


## 停止正在运行的布娃娃，或取消尚未执行的延迟启动。
func disable() -> void:
	var was_active := is_active
	_cancel_activation()
	if was_active:
		ragdoll_disabled.emit()


func _cancel_activation() -> void:
	_activation_generation += 1
	_rescuer = null
	_set_rescue_stage(RescueStage.NONE)
	_was_pulled = false
	if is_active:
		_restore_model_state()
	_current_phase = RagdollPhase.INACTIVE
	_death_anim_timer = 0.0
	_pending_impact_impulse = {}
	set_process(false)


func _exit_tree() -> void:
	_rescuer = null
	_set_rescue_stage(RescueStage.NONE)
	_was_pulled = false


func _restore_model_state() -> void:
	if is_instance_valid(_physical_simulator) and _physical_simulator.is_simulating_physics():
		_physical_simulator.physical_bones_stop_simulation()
	_set_bone_collision_enabled(false)
	if is_instance_valid(_skeleton):
		_restore_bone_poses()
	_saved_bone_poses.clear()
	if is_instance_valid(_animator):
		if _playing_death_animation:
			_animator.stop()
		_animator.active = _animator_was_active
	_playing_death_animation = false
	if is_instance_valid(_animation_tree):
		_animation_tree.active = _animation_tree_was_active
	if is_instance_valid(_hidden_weapon_mount):
		_hidden_weapon_mount.visible = _weapon_was_visible
	_hidden_weapon_mount = null
	for mesh in _hidden_mesh_layers:
		if is_instance_valid(mesh):
			mesh.layers = _hidden_mesh_layers[mesh]
	_hidden_mesh_layers.clear()


func _set_bone_collision_enabled(enabled: bool) -> void:
	var mask := (_config.ragdoll_collision_mask | PhysicsLayers.RAGDOLL) \
		& ~(PhysicsLayers.PLAYER_BODY | PhysicsLayers.CHARACTER | PhysicsLayers.SHELL_CASING)
	for entry in _physical_bone_entries:
		var bone: PhysicalBone3D = entry["bone"]
		if is_instance_valid(bone):
			bone.collision_layer = PhysicsLayers.RAGDOLL if enabled else PhysicsLayers.NONE
			bone.collision_mask = mask if enabled else PhysicsLayers.NONE


## 非相邻部位互相碰撞以阻止穿模；关节邻居、同父兄弟和祖孙骨骼保持例外，
## 避免静止姿态中本就重叠的胶囊体产生巨大分离冲量。
func _configure_self_collision_exceptions() -> void:
	if not _config.enable_self_collision:
		return
	for i in range(_physical_bone_entries.size()):
		var entry_a: Dictionary = _physical_bone_entries[i]
		var bone_a: PhysicalBone3D = entry_a["bone"]
		for j in range(i + 1, _physical_bone_entries.size()):
			var entry_b: Dictionary = _physical_bone_entries[j]
			if not _should_ignore_self_collision(entry_a, entry_b):
				continue
			var bone_b: PhysicalBone3D = entry_b["bone"]
			bone_a.add_collision_exception_with(bone_b)
			bone_b.add_collision_exception_with(bone_a)

func _should_ignore_self_collision(entry_a: Dictionary, entry_b: Dictionary) -> bool:
	var idx_a: int = entry_a["bone_idx"]
	var idx_b: int = entry_b["bone_idx"]
	var parent_a: int = entry_a["physical_parent_idx"]
	var parent_b: int = entry_b["physical_parent_idx"]
	if parent_a == idx_b or parent_b == idx_a:
		return true
	if parent_a >= 0 and parent_a == parent_b:
		return true
	return _is_close_ancestor(idx_a, idx_b, 2) or _is_close_ancestor(idx_b, idx_a, 2)

func _is_close_ancestor(ancestor_idx: int, bone_idx: int, max_steps: int) -> bool:
	var current := _skeleton.get_bone_parent(bone_idx)
	for _step in max_steps:
		if current < 0:
			return false
		if current == ancestor_idx:
			return true
		current = _skeleton.get_bone_parent(current)
	return false

# 私有 — 阶段切换 ──────────────────────────────────────────

## 从死亡动画切换到物理模拟阶段
func _start_physics_phase() -> void:
	if not is_instance_valid(_physical_simulator):
		GlobalLogger.error("RagdollSystem", "Cannot start physics without PhysicalBoneSimulator3D")
		disable()
		return

	_current_phase = RagdollPhase.RAGDOLL_PHYSICS

	if is_instance_valid(_animator):
		_animator.active = false
	_hide_model_parts_for_physics()

	# 物理骨架已经由场景资产完整定义，直接启动该模拟器下的全部预制骨骼。
	_physical_simulator.physical_bones_start_simulation()
	_set_bone_collision_enabled(true)
	_apply_inherited_velocity()

	# 用命中能量和质量计算动量后施加冲量
	_apply_impact_impulse(
		_pending_death_type,
		_pending_impact_direction,
		_pending_impact_energy_j,
		_pending_impact_mass_kg,
		_pending_impact_damage_type
	)
	_pending_impact_impulse = {}

	set_process(false)
	ragdoll_physics_started.emit()
	GlobalLogger.info("RagdollSystem", "Physics simulation started")


func _hide_model_parts_for_physics() -> void:
	if is_instance_valid(_weapon_mount):
		_hidden_weapon_mount = _weapon_mount
		_weapon_was_visible = _weapon_mount.visible
		_weapon_mount.visible = false

	if not _first_person:
		return
	var model_root := _skeleton.get_parent()
	if not is_instance_valid(model_root):
		return
	for node in model_root.find_children("*", "MeshInstance3D", true, false):
		var mesh := node as MeshInstance3D
		if (mesh.layers & 2) != 0:
			_hidden_mesh_layers[mesh] = mesh.layers
			mesh.layers = 2


## 将死亡瞬间 CharacterBody3D 的速度复制到全部物理骨骼。
## 这是速度继承，不属于枪械命中冲量；枪械冲量仍由 _apply_impact_impulse() 计算。
func _apply_inherited_velocity() -> void:
	if _pending_inherited_velocity.length_squared() <= 0.0001:
		return
	for entry in _physical_bone_entries:
		var bone := entry["bone"] as PhysicalBone3D
		if is_instance_valid(bone):
			bone.linear_velocity = _pending_inherited_velocity

# 私有 — 动能冲量 ────────────────────────────────────────────

## 根据命中动能计算弹头动量，再按骨骼质量比例分配总冲量。
## p = m*v = sqrt(2*m*E)，因此这里没有固定的牛顿力或固定击飞力。
func _apply_impact_impulse(
	death_type: DeathType,
	direction: Vector3,
	impact_energy_j: float,
	impact_mass_kg: float,
	impact_damage_type: MedicalEnums.DamageType
) -> void:
	if impact_energy_j <= 0.0:
		# 控制台直接 die()、失血死亡等没有命中能量，不制造虚假飞行动量。
		return

	var effective_mass := impact_mass_kg
	if effective_mass <= 0.0:
		# 普通子弹/破片没有质量就无法从能量唯一确定动量；不猜一个质量，
		# 防止调试伤害被误当成重物产生异常尸体飞行。
		if impact_damage_type == MedicalEnums.DamageType.BULLET or \
				impact_damage_type == MedicalEnums.DamageType.FRAGMENT:
			return
		effective_mass = _config.fallback_impact_mass_kg
	effective_mass = maxf(effective_mass, 0.001)

	var is_headshot: bool = death_type in [
		DeathType.FRONT_HEADSHOT, DeathType.BACK_HEADSHOT, DeathType.CROUCHING_HEADSHOT
	]
	# 布娃娃优先消费力系统缓存的冲量：死亡倒下方向与生前受击反馈同源。
	# 无提供者或无待用冲量时完全回退到下面的 energy→impulse 路径。
	var pending := _pending_impact_impulse
	var total_impulse := 0.0
	var transfer_ratio := 0.0
	var impulse_from_force_system := false
	if not pending.is_empty():
		var pending_direction: Vector3 = pending.get("direction", Vector3.ZERO)
		if pending_direction.length_squared() > 0.0:
			direction = pending_direction
		total_impulse = float(pending.get("impulse_ns", 0.0))
		impulse_from_force_system = total_impulse > 0.0
	else:
		transfer_ratio = _config.impact_energy_transfer
		if is_headshot:
			transfer_ratio = _config.headshot_energy_transfer
		elif death_type == DeathType.EXPLOSION or impact_damage_type == MedicalEnums.DamageType.EXPLOSION:
			transfer_ratio = _config.explosion_energy_transfer
		transfer_ratio = clampf(transfer_ratio, 0.0, 1.0)
		total_impulse = sqrt(2.0 * effective_mass * impact_energy_j) * transfer_ratio
	if total_impulse <= 0.0:
		return

	# 默认方向：死亡类型推断
	if direction == Vector3.ZERO:
		direction = _get_default_impact_direction(death_type)

	var dir_normalized := direction.normalized()

	# 收集受力骨骼；总冲量不能对每块骨骼重复全额施加。
	var targets: Array[PhysicalBone3D] = []
	var total_target_mass := 0.0
	for entry in _physical_bone_entries:
		var pb: PhysicalBone3D = entry["bone"]
		if not is_instance_valid(pb):
			continue
		var bn: String = pb.bone_name
		var is_upper := false
		for keyword in _config.upper_body_keywords:
			if keyword in bn:
				is_upper = true
				break
		if not is_upper:
			continue

		targets.append(pb)
		total_target_mass += maxf(pb.mass, 0.001)

	if targets.is_empty() or total_target_mass <= 0.0:
		return

	# 质量越大的骨骼获得的冲量份额越大，使同一组骨骼的初始速度响应一致。
	for target in targets:
		var mass_share := maxf(target.mass, 0.001) / total_target_mass
		target.apply_central_impulse(dir_normalized * total_impulse * mass_share)

	# 爆头：在已经按能量计算的总冲量之外，将少量动量集中到头部。
	if is_headshot:
		for entry in _physical_bone_entries:
			var pb: PhysicalBone3D = entry["bone"]
			if not is_instance_valid(pb):
				continue
			if "Head" in pb.bone_name:
				var extra_impulse := total_impulse * clampf(_config.headshot_extra_impulse_ratio, 0.0, 1.0)
				pb.apply_central_impulse(dir_normalized * extra_impulse)
				GlobalLogger.debug("RagdollSystem", "Headshot extra impulse on %s: %.2f kg*m/s" % [pb.bone_name, extra_impulse])
				break

	GlobalLogger.info("RagdollSystem", "Applied kinetic impulse %.2f kg*m/s (%s, E=%.1f J, m=%.5f kg, transfer=%.2f) across %d bones (dir: %s)" % \
		[total_impulse, "force_system" if impulse_from_force_system else "energy", impact_energy_j, effective_mass, transfer_ratio, targets.size(), dir_normalized])


## 从力提供者取走待用冲量；未接入或无缓存时返回空字典。
func _consume_pending_impulse() -> Dictionary:
	if not is_instance_valid(_force_provider):
		return {}
	return _force_provider.consume_pending_impulse()

## 根据死亡类型推断默认的冲击力方向（世界空间）
func _get_default_impact_direction(death_type: DeathType) -> Vector3:
	var local_direction: Vector3
	match death_type:
		DeathType.FRONT, DeathType.FRONT_HEADSHOT:
			local_direction = Vector3.BACK
		DeathType.BACK, DeathType.BACK_HEADSHOT:
			local_direction = Vector3.FORWARD
		DeathType.RIGHT:
			local_direction = Vector3.LEFT
		DeathType.EXPLOSION:
			local_direction = Vector3.UP + Vector3.BACK * 0.5
		DeathType.CROUCHING_HEADSHOT:
			local_direction = Vector3.BACK + Vector3.UP * 0.3
		_:
			local_direction = Vector3.BACK + Vector3.UP * 0.3
	var player := get_parent() as Node3D
	return player.global_basis * local_direction if is_instance_valid(player) else local_direction

# 私有 — 动画选择 ──────────────────────────────────────────

## 根据死亡类型返回 AnimationPlayer 中的动画路径
func _select_death_animation(death_type: DeathType) -> String:
	return DEATH_ANIM_PATHS.get(death_type, DEATH_ANIM_PATHS[DeathType.GENERIC])

# 私有 — 姿态保存/恢复 ──────────────────────────────────────

## 保存当前所有骨骼的全局姿态，供复活恢复使用
func _save_bone_poses() -> void:
	_saved_bone_poses.clear()
	var bone_count := _skeleton.get_bone_count()
	for i in bone_count:
		_saved_bone_poses[i] = _skeleton.get_bone_global_pose(i)
	GlobalLogger.debug("RagdollSystem", "Saved %d bone poses." % bone_count)

## 恢复之前保存的骨骼姿态（用于复活时从布娃娃状态恢复）
func _restore_bone_poses() -> void:
	if _saved_bone_poses.is_empty():
		return
	_skeleton.clear_bones_global_pose_override()
	var bone_count := _skeleton.get_bone_count()
	for i in bone_count:
		if _saved_bone_poses.has(i):
			# persistent=false：只覆盖一帧，避免死亡姿态永久压过复活后的 AnimationTree 输出
			_skeleton.set_bone_global_pose_override(i, _saved_bone_poses[i], 1.0, false)
	_saved_bone_poses.clear()
	GlobalLogger.debug("RagdollSystem", "Restored bone poses.")
