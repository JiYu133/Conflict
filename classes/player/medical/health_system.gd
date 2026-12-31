class_name HealthSystem
extends Node

## Defaults to the shared logger; callers may inject another LoggerService.
var _logger: LoggerService = GlobalLogger

# ============================================================
# 医疗子系统
# 功能：管理玩家的全部伤情、出血、意识状态；
#       通过 apply_damage() 接受所有伤害输入；
#       将致命伤映射到现有 DeathType 并调用 BasePlayer.die()。
# 用法：由 BasePlayer._initialize_subsystems() 创建并初始化。
#
# 数据流总览：
#   武器开火 → Ballistics.kinetic_energy() → HitResolver.resolve()
#       → DamageInfo → HealthSystem.apply_damage()
#           → _apply_structural_damage()  （创建 Wound，立即失血）
#           → _evaluate_state()           （状态机 + 死亡判定）
#   HealthSystem._physics_process()（每 tick_interval 秒）
#       → VitalsModel.total_bleed_rate() → 持续扣血 → blood_changed 信号
#
# 碰撞体生命周期：
#   存活：BoneAttachment3D + BodyHitbox（Area3D），由 _create_hitboxes() 在模型加载后创建
#   死亡：_on_player_died() 销毁全部 hitbox，后续命中由 PhysicalBone3D
#         ragdoll 碰撞体接管（HitResolver 按骨骼名映射部位）
#   复活：_on_player_revived() 重建 hitbox 并重置生理状态
# ============================================================

# 信号 ────────────────────────────────────────────────────────
signal damage_taken(info: DamageInfo)
signal wound_added(wound: Wound)
signal bleeding_changed(total_rate_ml_per_sec: float)
signal blood_changed(pct: float)
signal state_changed(new_state: MedicalEnums.HealthState)
signal went_unconscious
signal consciousness_state_changed(conscious: bool)
signal functional_incapacitation_changed(incapacitated: bool)
signal medically_died(death_type: PlayerRagdollSystem.DeathType, direction: Vector3)
signal pain_changed(level: float)
signal treatment_started(target: BasePlayer, treatment: int)
signal treatment_interrupted(target: BasePlayer, treatment: int, reason: StringName)
signal treatment_completed(target: BasePlayer, treatment: int)
signal consciousness_changed(level: float)
signal respiration_changed(effectiveness: float, oxygenation: float)
signal stress_changed(level: float, adrenaline_level: float)
## P2：器官受损/被摧毁（structure_id 见 AnatomyConfig，如 &"heart"）
signal organ_damaged(part: MedicalEnums.BodyPartId, structure_id: StringName, new_state: MedicalEnums.OrganState)
## P2：骨折
signal bone_fractured(part: MedicalEnums.BodyPartId, structure_id: StringName)

# 公开属性 ────────────────────────────────────────────────────
var vitals: VitalsModel = null
var current_state: MedicalEnums.HealthState = MedicalEnums.HealthState.HEALTHY
## Runtime debug switch for structural/medical damage. Hit feedback signals remain active.
var physical_damage_enabled: bool = true

# 私有 ─────────────────────────────────────────────────────
var _player: BasePlayer = null
var _config: HealthConfig = null
var _tick_timer: float = 0.0
var _death_cause: MedicalEnums.DeathCause = MedicalEnums.DeathCause.NONE
var _is_dead: bool:
	get: return _death_cause != MedicalEnums.DeathCause.NONE
var _conscious := true
var _incapacitated := false
var _critical_failure_time := -1.0
var _hitboxes: Array[BodyHitbox] = []  # 存活时的命中检测区域
var _anatomy: AnatomyConfig = null  # P2 解剖模型
var _rng := RandomNumberGenerator.new()  # 解剖损伤概率判定
var _morphine_time_remaining: float = 0.0

# 初始化 ────────────────────────────────────────────────────

func initialize(player: BasePlayer, config: HealthConfig) -> void:
	_player = player
	_config = config if config else HealthConfig.new()
	_morphine_time_remaining = 0.0
	vitals = VitalsModel.new()
	vitals.initialize(_config)
	_anatomy = _config.anatomy_config if _config.anatomy_config else AnatomyConfig.create_default()
	_rng.randomize()

	# 监听模型加载完成，创建 hitbox
	if _player.model_manager:
		_player.model_manager.model_loaded.connect(_on_model_loaded)
	else:
		_logger.warn("HealthSystem", "No model_manager found!")

	# 死亡时销毁 hitbox（命中检测交给布娃娃 PhysicalBone3D）；复活时重建并重置生理状态
	_player.died.connect(_on_player_died)
	_player.revived.connect(reset_for_spawn)
	if not _player.is_alive:
		_on_player_died()

# 生命周期 ──────────────────────────────────────────────────

func _physics_process(delta: float) -> void:
	if _is_dead or not vitals:
		return
	if _morphine_time_remaining > 0.0:
		var was_active := _morphine_time_remaining > 0.0
		_morphine_time_remaining = maxf(0.0, _morphine_time_remaining - delta)
		if was_active and is_zero_approx(_morphine_time_remaining):
			pain_changed.emit(get_effective_pain_level())
	_tick_timer += delta
	var interval := maxf(_config.tick_interval, 0.05)
	while _tick_timer >= interval and not _is_dead:
		_tick_timer -= interval
		_run_physiology_tick(interval)

# 公开 API ──────────────────────────────────────────────────

## 唯一伤害入口。所有伤害均需通过此函数流入。
func apply_damage(info: DamageInfo) -> void:
	if _is_dead or not info:
		return
	if not physical_damage_enabled or not is_finite(info.amount) or info.amount <= 0.0:
		damage_taken.emit(info)
		return
	var catastrophic_brain := _apply_structural_damage(info)
	damage_taken.emit(info)
	_update_perfusion(0.0)
	_recompute_respiration(0.0)
	_evaluate_state(0.0, info, catastrophic_brain)

## Toggle medical damage without disabling hit feedback (screen, impact, audio, etc.).
func set_physical_damage_enabled(enabled: bool) -> void:
	physical_damage_enabled = enabled

func is_physical_damage_enabled() -> bool:
	return physical_damage_enabled

## 应用治疗：按伤口和部位适用性管理具体医疗原因，不恢复通用生命值。
func apply_treatment(t: MedicalEnums.TreatmentType, part: MedicalEnums.BodyPartId) -> bool:
	if _is_dead or not vitals:
		return false
	var region := vitals.get_region(part)
	if not region:
		return false
	if not _can_apply_treatment_to_region(t, part, region):
		return false
	var treated := false
	match t:
		MedicalEnums.TreatmentType.BANDAGE:
			for wound in region.wounds:
				if wound.get_bleed_ml_per_sec() > 0.0 and not wound.is_bandaged and wound.bleed_rate <= MedicalEnums.BleedRate.VENOUS:
					wound.is_bandaged = true
					treated = true
		MedicalEnums.TreatmentType.TOURNIQUET:
			if _is_limb_part(part):
				for wound in region.wounds:
					if wound.get_bleed_ml_per_sec() > 0.0 and not wound.is_tourniqueted:
						wound.is_tourniqueted = true
						treated = true
		MedicalEnums.TreatmentType.CHEST_SEAL:
			if part == MedicalEnums.BodyPartId.TORSO:
				for wound in region.wounds:
					if wound.is_open_chest_wound and not wound.is_chest_sealed:
						wound.is_chest_sealed = true
						treated = true
		MedicalEnums.TreatmentType.WOUND_PACKING:
			for wound in region.wounds:
				if wound.is_packable and not wound.is_packed and (wound.get_bleed_ml_per_sec() > 0.0 or wound.get_internal_bleed_ml_per_sec() > 0.0):
					wound.is_packed = true
					treated = true
		MedicalEnums.TreatmentType.SPLINT:
			for bone in region.fractured_bones:
				if not region.is_splinted(bone):
					region.splinted_bones.append(bone)
					treated = true
		MedicalEnums.TreatmentType.MORPHINE:
			if vitals.pain_level > 0.0 and _morphine_time_remaining <= 0.0:
				_morphine_time_remaining = _config.morphine_duration
				treated = true
	if treated:
		_recompute_respiration(0.0)
		respiration_changed.emit(vitals.breathing_effectiveness, vitals.oxygenation)
		vitals.recompute_pain()
		bleeding_changed.emit(vitals.total_bleed_rate())
		pain_changed.emit(get_effective_pain_level())
		_evaluate_state(0.0)
	return treated

func get_first_treatable_part(t: MedicalEnums.TreatmentType) -> int:
	if _is_dead or not vitals:
		return -1
	for part_id in vitals.regions:
		var part: MedicalEnums.BodyPartId = int(part_id)
		var region := vitals.regions[part_id] as BodyRegion
		if _can_apply_treatment_to_region(t, part, region):
			return part
	return -1

func _can_apply_treatment_to_region(t: MedicalEnums.TreatmentType, part: MedicalEnums.BodyPartId, region: BodyRegion) -> bool:
	match t:
		MedicalEnums.TreatmentType.BANDAGE:
			for wound in region.wounds:
				if wound.get_bleed_ml_per_sec() > 0.0 and not wound.is_bandaged and wound.bleed_rate <= MedicalEnums.BleedRate.VENOUS:
					return true
		MedicalEnums.TreatmentType.TOURNIQUET:
			if _is_limb_part(part):
				for wound in region.wounds:
					if wound.get_bleed_ml_per_sec() > 0.0 and not wound.is_tourniqueted:
						return true
		MedicalEnums.TreatmentType.CHEST_SEAL:
			if part == MedicalEnums.BodyPartId.TORSO:
				for wound in region.wounds:
					if wound.is_open_chest_wound and not wound.is_chest_sealed:
						return true
		MedicalEnums.TreatmentType.WOUND_PACKING:
			for wound in region.wounds:
				if wound.is_packable and not wound.is_packed and (wound.get_bleed_ml_per_sec() > 0.0 or wound.get_internal_bleed_ml_per_sec() > 0.0):
					return true
		MedicalEnums.TreatmentType.SPLINT:
			for bone in region.fractured_bones:
				if not region.is_splinted(bone):
					return true
		MedicalEnums.TreatmentType.MORPHINE:
			return vitals.pain_level > 0.0 and _morphine_time_remaining <= 0.0
	return false

func _is_limb_part(part: MedicalEnums.BodyPartId) -> bool:
	return part in [
		MedicalEnums.BodyPartId.LEFT_UPPER_ARM, MedicalEnums.BodyPartId.LEFT_FOREARM,
		MedicalEnums.BodyPartId.RIGHT_UPPER_ARM, MedicalEnums.BodyPartId.RIGHT_FOREARM,
		MedicalEnums.BodyPartId.LEFT_THIGH, MedicalEnums.BodyPartId.LEFT_CALF,
		MedicalEnums.BodyPartId.RIGHT_THIGH, MedicalEnums.BodyPartId.RIGHT_CALF,
	]

## 返回血量百分比（0.0–1.0）
func get_blood_pct() -> float:
	return vitals.get_blood_pct()

## 返回指定部位的健康度（0.0–1.0，基于累积伤口严重度）
## 0.0 = 摧毁级伤情，1.0 = 完好无损
func get_part_health(part: MedicalEnums.BodyPartId) -> float:
	var region := vitals.get_region(part)
	if not region:
		return 0.0
	var total_severity := region.get_total_severity()
	# 将累积 severity 映射到 0.0–1.0，severity=0 → 1.0，severity>=3.0 → 0.0
	return clampf(1.0 - total_severity / 3.0, 0.0, 1.0)

## 返回当前生理状态
func get_state() -> MedicalEnums.HealthState:
	return current_state

func is_conscious() -> bool:
	return _conscious

## True while alive and unable to act, including while unconscious.
func is_functionally_incapacitated() -> bool:
	return _incapacitated

func get_death_cause() -> MedicalEnums.DeathCause:
	return _death_cause

func notify_treatment_started(target: BasePlayer, treatment: int) -> void:
	treatment_started.emit(target, treatment)

func notify_treatment_interrupted(target: BasePlayer, treatment: int, reason: StringName) -> void:
	treatment_interrupted.emit(target, treatment, reason)

func notify_treatment_completed(target: BasePlayer, treatment: int) -> void:
	treatment_completed.emit(target, treatment)

func get_effective_pain_level() -> float:
	if not vitals:
		return 0.0
	var pain := vitals.pain_level
	if _morphine_time_remaining > 0.0:
		pain *= 1.0 - _config.morphine_pain_reduction
	return clampf(pain - vitals.adrenaline_level * _config.adrenaline_pain_tolerance, 0.0, 1.0)


## Normalized physiological and acute stress inputs for the aiming pose.
func get_aim_tremor_factors() -> Vector2:
	if not vitals or _is_dead or _incapacitated:
		return Vector2.ZERO
	var pain := smoothstep(0.5, 0.9, get_effective_pain_level())
	var poor_perfusion := 1.0 - smoothstep(0.48, 0.77, vitals.perfusion)
	var low_oxygen := 1.0 - smoothstep(0.48, 0.8, vitals.oxygenation)
	return Vector2(maxf(pain, maxf(poor_perfusion, low_oxygen)),
		maxf(vitals.stress_level, vitals.adrenaline_level))

func revive_from_unconscious() -> bool:
	if _is_dead or _conscious or not vitals:
		return false
	_evaluate_state(0.0)
	return _conscious

## 为新一局出生重置医疗状态。不是救助或治疗 API。
func reset_for_spawn() -> void:
	if not vitals or not _player.is_alive:
		return
	vitals.initialize(_config)
	_morphine_time_remaining = 0.0
	_tick_timer = 0.0
	_critical_failure_time = -1.0
	_death_cause = MedicalEnums.DeathCause.NONE
	_set_patient_state(true, false, MedicalEnums.HealthState.HEALTHY)
	_player.reset_medical_presentation()
	_create_hitboxes()
	blood_changed.emit(vitals.get_blood_pct())
	bleeding_changed.emit(0.0)
	pain_changed.emit(0.0)
	consciousness_changed.emit(1.0)
	respiration_changed.emit(1.0, 1.0)
	stress_changed.emit(0.0, 0.0)

## 切换碰撞体可视化（调试用）
func set_hitboxes_visible(visible: bool) -> void:
	for hitbox in _hitboxes:
		if is_instance_valid(hitbox):
			hitbox.set_debug_visible(visible)

## 返回全部存活 hitbox 的物理 RID，供射手在 hitscan 射线中排除自身
func get_hitbox_rids() -> Array[RID]:
	var rids: Array[RID] = []
	for hitbox in _hitboxes:
		if is_instance_valid(hitbox):
			rids.append(hitbox.get_rid())
	return rids


## Returns a value-only snapshot of the current bone-following hitbox anchors
## in player-local space. This is deliberately the body's core pose envelope,
## not the union of every medical shape AABB: fitting the rectangular corners
## of hands, feet, and rotated hit volumes into one capsule greatly overstates
## the space occupied by the character. HealthSystem remains the sole owner of
## hitbox nodes; movement receives only this immutable AABB value.
func get_collision_envelope() -> AABB:
	if not _player:
		return AABB()
	var minimum := Vector3.INF
	var maximum := -Vector3.INF
	var has_center := false
	var player_inverse := _player.global_transform.affine_inverse()
	for hitbox in _hitboxes:
		if not is_instance_valid(hitbox):
			continue
		var center := hitbox.get_center_in_space(player_inverse)
		if not center.is_finite():
			continue
		minimum = minimum.min(center)
		maximum = maximum.max(center)
		has_center = true
	return AABB(minimum, maximum - minimum) if has_center else AABB()


func get_visual_body_bounds() -> AABB:
	if not _player:
		return AABB()
	var merged := AABB()
	var has_bounds := false
	var player_inverse := _player.global_transform.affine_inverse()
	for hitbox in _hitboxes:
		if not is_instance_valid(hitbox):
			continue
		var bounds := hitbox.get_bounds_in_space(player_inverse)
		if bounds.size == Vector3.ZERO:
			continue
		merged = merged.merge(bounds) if has_bounds else bounds
		has_bounds = true
	return merged if has_bounds else AABB()


## Resolves a presentation-safe snapshot of the most important external bleed.
## Visual components receive this world position through an injected Callable;
## they never traverse VitalsModel, Wound, or the player skeleton themselves.
func get_major_external_bleed_world_position() -> Vector3:
	if not _player:
		return Vector3.INF
	var best_wound: Wound = null
	for region_value in vitals.regions.values():
		var region := region_value as BodyRegion
		if not region:
			continue
		for wound_value in region.wounds:
			var wound := wound_value as Wound
			if not wound or wound.is_bandaged or wound.is_tourniqueted:
				continue
			if wound.bleed_rate == MedicalEnums.BleedRate.NONE:
				continue
			if best_wound == null or _is_higher_priority_external_bleed(wound, best_wound):
				best_wound = wound
	if not best_wound:
		return _player.global_position
	return _wound_world_position(best_wound)


func _is_higher_priority_external_bleed(candidate: Wound, current: Wound) -> bool:
	if candidate.bleed_rate != current.bleed_rate:
		return candidate.bleed_rate > current.bleed_rate
	return candidate.severity > current.severity


func _wound_world_position(wound: Wound) -> Vector3:
	if wound.has_bone_local_position and not wound.anchor_bone.is_empty():
		var anchored_position := _bone_world_position(wound.anchor_bone, wound.bone_local_position)
		if anchored_position != Vector3.INF:
			return anchored_position
	if wound.has_hit_position:
		return wound.hit_position
	for fallback_name in _fallback_bone_names(wound.body_part):
		var fallback_position := _bone_world_position(fallback_name, Vector3.ZERO)
		if fallback_position != Vector3.INF:
			return fallback_position
	return _player.global_position


func _bone_world_position(bone_name: String, local_entry: Vector3) -> Vector3:
	if not _player.model_manager or not _player.model_manager.skeleton:
		return Vector3.INF
	var skeleton: Skeleton3D = _player.model_manager.skeleton
	var bone_index := skeleton.find_bone(bone_name)
	if bone_index < 0:
		return Vector3.INF
	var bone_world_transform := skeleton.global_transform * skeleton.get_bone_global_pose(bone_index)
	return bone_world_transform * local_entry


func _fallback_bone_names(part: MedicalEnums.BodyPartId) -> Array[String]:
	match part:
		MedicalEnums.BodyPartId.HEAD: return ["mixamorig_Head", "Head"]
		MedicalEnums.BodyPartId.TORSO: return ["mixamorig_Spine2", "mixamorig_Spine1", "Spine2"]
		MedicalEnums.BodyPartId.LEFT_UPPER_ARM: return ["mixamorig_LeftArm", "LeftArm"]
		MedicalEnums.BodyPartId.LEFT_FOREARM: return ["mixamorig_LeftForeArm", "LeftForeArm"]
		MedicalEnums.BodyPartId.RIGHT_UPPER_ARM: return ["mixamorig_RightArm", "RightArm"]
		MedicalEnums.BodyPartId.RIGHT_FOREARM: return ["mixamorig_RightForeArm", "RightForeArm"]
		MedicalEnums.BodyPartId.LEFT_THIGH: return ["mixamorig_LeftUpLeg", "LeftUpLeg"]
		MedicalEnums.BodyPartId.LEFT_CALF: return ["mixamorig_LeftLeg", "LeftLeg"]
		MedicalEnums.BodyPartId.RIGHT_THIGH: return ["mixamorig_RightUpLeg", "RightUpLeg"]
		MedicalEnums.BodyPartId.RIGHT_CALF: return ["mixamorig_RightLeg", "RightLeg"]
	return [""]

# 状态乘数查询（P4）
func get_movement_speed_multiplier() -> float:
	if not vitals:
		return 1.0
	var mult := 1.0
	# 失血影响
	if vitals.get_blood_pct() <= _config.critical_blood_threshold_pct:
		mult *= 0.85
	mult *= 1.0 - get_effective_pain_level() * _config.pain_movement_penalty
	# 腿部骨折/出血
	for part: int in [
		MedicalEnums.BodyPartId.LEFT_THIGH,  MedicalEnums.BodyPartId.LEFT_CALF,
		MedicalEnums.BodyPartId.RIGHT_THIGH, MedicalEnums.BodyPartId.RIGHT_CALF,
	]:
		var region := vitals.get_region(part)
		if not region:
			continue
		if _region_has_fracture(region):
			mult *= _config.splinted_leg_multiplier if _region_fully_splinted(region) else _config.fractured_leg_multiplier
		mult *= _limb_bleed_multiplier(region, 0.55, 0.80)
	return maxf(mult, 0.0)


func get_aim_stability_multiplier() -> float:
	if not vitals:
		return 1.0
	var mult := 1.0
	# 失血影响
	if vitals.get_blood_pct() <= _config.critical_blood_threshold_pct:
		mult *= 0.80
	mult *= 1.0 - get_effective_pain_level() * _config.pain_aim_penalty
	# 呼吸受损
	mult *= vitals.breathing_effectiveness
	# 手臂骨折/出血
	for part: int in [
		MedicalEnums.BodyPartId.LEFT_UPPER_ARM,  MedicalEnums.BodyPartId.LEFT_FOREARM,
		MedicalEnums.BodyPartId.RIGHT_UPPER_ARM, MedicalEnums.BodyPartId.RIGHT_FOREARM,
	]:
		var region := vitals.get_region(part)
		if not region:
			continue
		if _region_has_fracture(region):
			mult *= _config.splinted_arm_multiplier if _region_fully_splinted(region) else _config.fractured_arm_multiplier
		mult *= _limb_bleed_multiplier(region, 0.55, 0.75)
	# 体力耗尽
	if _player.stamina_system:
		mult *= _player.stamina_system.get_aim_stability_multiplier()
	return maxf(mult, 0.0)


## 换弹速度乘数（体力耗尽时降低，供武器系统调用）
func get_reload_speed_multiplier() -> float:
	if not _player or not _player.stamina_system:
		return 1.0
	return _player.stamina_system.get_reload_speed_multiplier()


## 当前疼痛等级（0.0–1.0）
func get_pain_level() -> float:
	return vitals.pain_level if vitals else 0.0


## 腿骨折或体力配置禁止时禁止跳跃
func can_jump() -> bool:
	if not vitals:
		return true
	for part: int in [
		MedicalEnums.BodyPartId.LEFT_THIGH,  MedicalEnums.BodyPartId.LEFT_CALF,
		MedicalEnums.BodyPartId.RIGHT_THIGH, MedicalEnums.BodyPartId.RIGHT_CALF,
	]:
		var region := vitals.get_region(part)
		if region and _region_has_fracture(region):
			return false
	if _player.stamina_system and not _player.stamina_system.allows_jump():
		return false
	return true


func can_sprint() -> bool:
	if not vitals:
		return true
	if vitals.get_blood_pct() <= _config.critical_blood_threshold_pct:
		return false
	for part: int in [
		MedicalEnums.BodyPartId.LEFT_THIGH,  MedicalEnums.BodyPartId.LEFT_CALF,
		MedicalEnums.BodyPartId.RIGHT_THIGH, MedicalEnums.BodyPartId.RIGHT_CALF,
	]:
		var region := vitals.get_region(part)
		if not region:
			continue
		if _region_has_fracture(region):
			return false
		for w in region.wounds:
			if (w as Wound).get_bleed_ml_per_sec() > 0.0 and (w as Wound).bleed_rate == MedicalEnums.BleedRate.ARTERIAL:
				return false
	if _player.stamina_system and not _player.stamina_system.allows_sprint():
		return false
	return true


func _region_has_fracture(region: BodyRegion) -> bool:
	return region.fractured_bones.size() > 0

func _region_fully_splinted(region: BodyRegion) -> bool:
	if region.fractured_bones.is_empty():
		return false
	for bone in region.fractured_bones:
		if not region.is_splinted(bone):
			return false
	return true


## arterial_mult: 动脉出血乘数, venous_mult: 静脉/毛细乘数
func _limb_bleed_multiplier(region: BodyRegion, arterial_mult: float, venous_mult: float) -> float:
	var highest := MedicalEnums.BleedRate.NONE
	for w in region.wounds:
		var wound := w as Wound
		if wound.get_bleed_ml_per_sec() <= 0.0:
			continue
		var rate: int = wound.bleed_rate
		if rate > highest:
			highest = rate
	match highest:
		MedicalEnums.BleedRate.ARTERIAL:
			return arterial_mult
		MedicalEnums.BleedRate.VENOUS, MedicalEnums.BleedRate.CAPILLARY:
			return venous_mult
		_:
			return 1.0

# 私有 — 伤害处理 ──────────────────────────────────────────

## 将 DamageInfo 转化为 Wound 并写入对应 BodyRegion。
## 同时触发立即失血（液压冲击近似）并发出 bleeding_changed 信号。
func _apply_structural_damage(info: DamageInfo) -> bool:
	var region := vitals.get_region(info.body_part)
	if not region:
		_logger.warn("HealthSystem", "Unknown body part: %d" % info.body_part)
		return false

	# 动能 → 伤口严重度（无 HP 概念）
	# severity = KE / ke_per_severity_unit
	# 例：600J 基准，600J → 1.0 severity（重伤），1200J → 2.0（极重）
	var severity: float = info.amount / _config.ke_per_severity_unit

	# 创建伤口（软组织出血分类；动脉出血由下方解剖判定升级）
	var wound := _build_wound(info, severity)

	# P2：解剖判定——伤道是否伤及器官/骨骼/大血管
	var catastrophic_brain := _resolve_anatomy(info, wound, severity, region)

	region.add_wound(wound)
	wound_added.emit(wound)

	# 立即失血（液压冲击效应近似）
	var immediate_loss: float = severity * _config.immediate_blood_loss_per_severity
	vitals.blood_volume_ml = maxf(0.0, vitals.blood_volume_ml - immediate_loss)
	if immediate_loss > 0.0:
		blood_changed.emit(vitals.get_blood_pct())

	bleeding_changed.emit(vitals.total_bleed_rate())
	return catastrophic_brain


## P2：沿伤道求解内部结构损伤，并将结果写回伤口/部位状态。
## 有伤道信息（存活时命中 hitbox）→ 几何相交判定；
## 无伤道信息（爆炸/调试注入）→ 按截面占比盲判。
## 盲判、推测入射方向以及空腔波及只产生累积损伤。
func _resolve_anatomy(info: DamageInfo, wound: Wound, severity: float, region: BodyRegion) -> bool:
	var hits: Array
	var has_channel := info.has_wound_channel()
	if has_channel:
		hits = AnatomySolver.solve_channel(
			info.local_entry, info.local_direction, info.amount,
			_anatomy.get_structures_for_bone(info.anchor_bone), _anatomy, _rng
		)
	else:
		hits = AnatomySolver.solve_blind(
			info.amount, _anatomy.get_structures_for_part(info.body_part), _rng
		)

	var catastrophic_brain := false
	for h in hits:
		var hit := h as AnatomySolver.StructureHit
		var s := hit.structure
		if s.body_part != info.body_part:
			continue
		match s.type:
			MedicalEnums.StructureType.MAJOR_VESSEL:
				_apply_vessel_damage(s, wound)
			MedicalEnums.StructureType.ORGAN:
				var damage := severity * hit.damage_factor
				_apply_organ_damage(s, wound, damage, region)
				if s.breathing_penalty > 0.0 and has_channel and wound.type == MedicalEnums.WoundType.PENETRATING:
					wound.is_open_chest_wound = true
				if s.catastrophic_brain_injury and has_channel and hit.direct \
						and not info.wound_direction_inferred and damage >= s.destroy_damage_threshold:
					catastrophic_brain = true
			MedicalEnums.StructureType.BONE:
				_apply_bone_fracture(s, wound, region)
	return catastrophic_brain


## 大血管破裂：按血管定义升级伤口的外部/内部出血等级
func _apply_vessel_damage(s: AnatomyStructure, wound: Wound) -> void:
	if s.bleed_is_internal:
		wound.internal_bleed_rate = maxi(wound.internal_bleed_rate, s.severed_bleed) as MedicalEnums.BleedRate
	else:
		wound.bleed_rate = maxi(wound.bleed_rate, s.severed_bleed) as MedicalEnums.BleedRate
		if wound.type in [MedicalEnums.WoundType.PENETRATING, MedicalEnums.WoundType.LACERATION]:
			wound.is_packable = true
	_logger.info("HealthSystem", "Vessel severed: %s (%s, %s)" % [
		s.display_name, MedicalEnums.BleedRate.keys()[s.severed_bleed],
		"internal" if s.bleed_is_internal else "external"
	])


## 器官损伤：累积损伤及相应的内出血。
func _apply_organ_damage(s: AnatomyStructure, wound: Wound, damage: float, region: BodyRegion) -> void:
	var total: float = region.add_organ_damage(s.structure_id, damage)
	var new_state := MedicalEnums.OrganState.DESTROYED if total >= s.destroy_damage_threshold \
		else MedicalEnums.OrganState.DAMAGED

	var bleed: MedicalEnums.BleedRate = s.internal_bleed_destroyed \
		if new_state == MedicalEnums.OrganState.DESTROYED else s.internal_bleed_damaged
	wound.internal_bleed_rate = maxi(wound.internal_bleed_rate, bleed) as MedicalEnums.BleedRate

	organ_damaged.emit(s.body_part, s.structure_id, new_state)
	_logger.info("HealthSystem", "Organ %s: damage %.2f (total %.2f) → %s" % [
		s.display_name, damage, total, MedicalEnums.OrganState.keys()[new_state]
	])


## 骨折：记录到部位、追加疼痛（幂等——同一骨骼只折一次）
func _apply_bone_fracture(s: AnatomyStructure, wound: Wound, region: BodyRegion) -> void:
	if region.is_fractured(s.structure_id):
		return
	region.add_fracture(s.structure_id)
	wound.pain_contribution += 0.3  # 骨折剧痛（P4 神经系统消费）
	bone_fractured.emit(s.body_part, s.structure_id)
	_logger.info("HealthSystem", "Bone fractured: %s" % s.display_name)

## 根据 DamageInfo 和 severity 构建 Wound 实例。
## WoundType 由伤害类型决定：BULLET→PENETRATING，EXPLOSION→BLAST_TRAUMA，其余→BLUNT_TRAUMA。
## [返回] 已填充好所有字段的 Wound（尚未加入 region，由调用方负责）。
func _build_wound(info: DamageInfo, severity: float) -> Wound:
	var w := Wound.new()
	w.wound_id = vitals.allocate_wound_id()
	w.body_part = info.body_part
	w.anchor_bone = info.anchor_bone
	w.hit_position = info.hit_position
	w.has_hit_position = info.hit_position != Vector3.ZERO
	if w.has_hit_position and not w.anchor_bone.is_empty() and _player.model_manager and _player.model_manager.skeleton:
		var skeleton: Skeleton3D = _player.model_manager.skeleton
		var bone_index := skeleton.find_bone(w.anchor_bone)
		if bone_index >= 0:
			var bone_world_transform := skeleton.global_transform * skeleton.get_bone_global_pose(bone_index)
			w.bone_local_position = bone_world_transform.affine_inverse() * w.hit_position
			w.has_bone_local_position = true
	match info.type:
		MedicalEnums.DamageType.BULLET, MedicalEnums.DamageType.FRAGMENT:
			w.type = MedicalEnums.WoundType.PENETRATING
		MedicalEnums.DamageType.EXPLOSION:
			w.type = MedicalEnums.WoundType.BLAST_TRAUMA
		_:
			w.type = MedicalEnums.WoundType.BLUNT_TRAUMA

	w.severity = severity
	w.bleed_rate = _classify_soft_tissue_bleed(severity)
	w.is_packable = w.type in [MedicalEnums.WoundType.PENETRATING, MedicalEnums.WoundType.LACERATION] and w.bleed_rate >= MedicalEnums.BleedRate.VENOUS
	w.pain_contribution = severity * 0.5  # P4 存根
	return w

## P2 软组织出血分类：仅产生 毛细/静脉 两级。
## 动脉出血【不再】由"部位 + 能量"直接决定——旧逻辑对大腿/躯干命中
## 100% 判定动脉出血是错误的。现在 ARTERIAL 只能由 _resolve_anatomy()
## 判定伤道确实伤及大血管（AnatomyStructure MAJOR_VESSEL）后升级产生；
## 动能只影响伤道长度/空腔大小/损伤概率，不直接决定出血类型。
func _classify_soft_tissue_bleed(severity: float) -> MedicalEnums.BleedRate:
	if severity >= _config.venous_severity_threshold:
		return MedicalEnums.BleedRate.VENOUS
	elif severity >= _config.capillary_severity_threshold:
		return MedicalEnums.BleedRate.CAPILLARY
	return MedicalEnums.BleedRate.NONE

# 私有 — 生理 Tick ──────────────────────────────────────────

## 生理 tick：每 tick_interval 秒调用一次。
## P1 外部出血 + P2 内部出血（器官/体腔内大血管，绷带无效）；
## P3 加入呼吸系统；P4 加入疼痛/意识。
func _run_physiology_tick(dt: float) -> void:
	var external: float = vitals.total_bleed_rate()
	var internal: float = vitals.total_internal_bleed_rate()
	var total: float = external + internal
	if total > 0.0:
		vitals.blood_volume_ml = maxf(0.0, vitals.blood_volume_ml - total * dt)
		blood_changed.emit(vitals.get_blood_pct())
	_update_perfusion(dt)
	_update_stress(dt, total)
	_recompute_respiration(dt)
	respiration_changed.emit(vitals.breathing_effectiveness, vitals.oxygenation)

	# 疼痛等级：每 tick 由伤口 pain_contribution 汇总
	vitals.recompute_pain()
	pain_changed.emit(get_effective_pain_level())

	_evaluate_state(dt)
	if not _is_dead:
		var target_consciousness := 0.0
		if _conscious:
			target_consciousness = clampf(minf(vitals.perfusion, vitals.oxygenation) \
				+ vitals.adrenaline_level * _config.adrenaline_consciousness_bonus, 0.0, 1.0)
		_set_consciousness_level(move_toward(vitals.consciousness_level, target_consciousness, dt * 2.0))

# 私有 — 状态评估与死亡桥 ──────────────────────────────────

func _update_perfusion(dt: float) -> void:
	if dt > 0.0:
		var cardiac_penalty := 0.0
		for structure in _anatomy.structures:
			if structure.type == MedicalEnums.StructureType.ORGAN and structure.cardiac_output_penalty > 0.0:
				var region := vitals.get_region(structure.body_part)
				var damage := region.get_organ_damage(structure.structure_id)
				var destruction := clampf(damage / maxf(structure.destroy_damage_threshold, 0.001), 0.0, 1.0)
				cardiac_penalty += destruction * structure.cardiac_output_penalty
		var target_output := clampf(1.0 - cardiac_penalty, 0.0, 1.0)
		vitals.cardiac_output = move_toward(vitals.cardiac_output, target_output, _config.cardiac_output_change_rate * dt)
	vitals.perfusion = vitals.get_blood_pct() * vitals.cardiac_output

func _recompute_respiration(dt: float) -> void:
	var lung_penalty := 0.0
	for structure in _anatomy.structures:
		if structure.type == MedicalEnums.StructureType.ORGAN and structure.breathing_penalty > 0.0:
			var region := vitals.get_region(structure.body_part)
			var damage := region.get_organ_damage(structure.structure_id)
			lung_penalty += minf(1.0, damage) * structure.breathing_penalty
	for wound in vitals.get_region(MedicalEnums.BodyPartId.TORSO).wounds:
		if wound.is_open_chest_wound and not wound.is_chest_sealed:
			lung_penalty += _config.open_chest_wound_penalty
	var target := clampf(1.0 - lung_penalty - vitals.adrenaline_level * _config.adrenaline_respiratory_load, 0.0, 1.0)
	vitals.breathing_effectiveness = target
	var oxygenation_rate := _config.oxygenation_decline_rate if target < vitals.oxygenation else _config.oxygenation_recovery_rate
	vitals.oxygenation = move_toward(vitals.oxygenation, target, oxygenation_rate * dt)

func _update_stress(dt: float, total_bleed_rate: float) -> void:
	if not _config.stress_enabled:
		vitals.stress_level = 0.0
		vitals.adrenaline_level = 0.0
		stress_changed.emit(0.0, 0.0)
		return
	var threatened := total_bleed_rate >= _config.stress_bleed_rate_threshold or vitals.get_blood_pct() <= _config.stress_critical_blood_pct or current_state in [MedicalEnums.HealthState.CRITICAL, MedicalEnums.HealthState.UNCONSCIOUS]
	if not threatened:
		for part_id: int in vitals.regions:
			for wound in (vitals.regions[part_id] as BodyRegion).wounds:
				if wound.severity >= _config.stress_severe_wound_threshold:
					threatened = true
					break
	if threatened:
		vitals.stress_time_remaining = _config.stress_duration
		vitals.stress_level = move_toward(vitals.stress_level, 1.0, _config.stress_rise_rate * dt)
	else:
		vitals.stress_time_remaining = maxf(0.0, vitals.stress_time_remaining - dt)
		if vitals.stress_time_remaining <= 0.0:
			vitals.stress_level = move_toward(vitals.stress_level, 0.0, _config.stress_decay_rate * dt)
	vitals.adrenaline_level = vitals.stress_level
	stress_changed.emit(vitals.stress_level, vitals.adrenaline_level)

func is_respiratory_arrest() -> bool:
	return vitals != null and vitals.oxygenation <= _config.respiratory_arrest_threshold

func is_circulatory_arrest() -> bool:
	return vitals != null and vitals.perfusion <= _config.circulatory_arrest_threshold

func _evaluate_state(dt: float, impact: DamageInfo = null, catastrophic_brain: bool = false) -> void:
	if _is_dead:
		return
	if catastrophic_brain:
		_trigger_death(MedicalEnums.DeathCause.CATASTROPHIC_BRAIN_INJURY, impact)
		return

	var failure := _get_failing_physiology()
	if failure == MedicalEnums.DeathCause.NONE:
		_critical_failure_time = -1.0
	else:
		_critical_failure_time = 0.0 if _critical_failure_time < 0.0 else _critical_failure_time + dt
		if _critical_failure_time >= _config.fatal_physiology_duration:
			_trigger_death(failure)
			return

	var conscious := failure == MedicalEnums.DeathCause.NONE \
		and vitals.get_blood_pct() > _config.unconscious_blood_threshold_pct \
		and vitals.perfusion > _config.unconscious_perfusion_threshold \
		and vitals.oxygenation > _config.unconscious_oxygenation_threshold
	if conscious and not _conscious:
		conscious = vitals.perfusion >= _config.revive_min_perfusion \
			and vitals.oxygenation >= _config.revive_min_oxygenation

	var incapacitated := not conscious or vitals.perfusion <= _config.incapacitation_perfusion_threshold \
		or vitals.oxygenation <= _config.incapacitation_oxygenation_threshold
	if not incapacitated and _incapacitated:
		incapacitated = vitals.perfusion < _config.function_recovery_min_perfusion \
			or vitals.oxygenation < _config.function_recovery_min_oxygenation
	_set_patient_state(conscious, incapacitated, _compute_state(conscious, incapacitated), impact)


func _get_failing_physiology() -> MedicalEnums.DeathCause:
	if vitals.get_blood_pct() <= _config.fatal_blood_threshold_pct:
		return MedicalEnums.DeathCause.HEMORRHAGE
	if is_circulatory_arrest():
		return MedicalEnums.DeathCause.CIRCULATORY_FAILURE
	if is_respiratory_arrest():
		return MedicalEnums.DeathCause.RESPIRATORY_FAILURE
	return MedicalEnums.DeathCause.NONE


func _compute_state(conscious: bool, incapacitated: bool) -> MedicalEnums.HealthState:
	if not conscious:
		return MedicalEnums.HealthState.UNCONSCIOUS
	if incapacitated or vitals.get_blood_pct() <= _config.critical_blood_threshold_pct:
		return MedicalEnums.HealthState.CRITICAL
	for region: BodyRegion in vitals.regions.values():
		if not region.wounds.is_empty():
			return MedicalEnums.HealthState.INJURED
	return MedicalEnums.HealthState.HEALTHY


func _set_patient_state(conscious: bool, incapacitated: bool, state: MedicalEnums.HealthState, impact: DamageInfo = null) -> void:
	var consciousness_transition := _conscious != conscious
	var functional_transition := _incapacitated != incapacitated
	var summary_transition := current_state != state
	_conscious = conscious
	_incapacitated = incapacitated
	current_state = state

	if state != MedicalEnums.HealthState.DEAD:
		if functional_transition:
			if not incapacitated and _player.ragdoll_system:
				_player.ragdoll_system.place_actor_for_medical_recovery(_player)
			_player.set_medical_incapacitation(incapacitated, impact)
		if consciousness_transition:
			_player.set_medical_consciousness(conscious)
	if consciousness_transition:
		consciousness_state_changed.emit(conscious)
		if not conscious and state != MedicalEnums.HealthState.DEAD:
			went_unconscious.emit()
	if functional_transition:
		functional_incapacitation_changed.emit(incapacitated)
	if summary_transition:
		state_changed.emit(state)


func _set_consciousness_level(level: float) -> void:
	if is_equal_approx(level, vitals.consciousness_level):
		return
	vitals.consciousness_level = level
	consciousness_changed.emit(level)


func _trigger_death(cause: MedicalEnums.DeathCause, impact: DamageInfo = null) -> void:
	_death_cause = cause
	var impact_direction := impact.direction if impact and impact.direction.is_finite() else Vector3.ZERO
	var death_type := _resolve_death_type(cause, impact_direction)
	var impact_energy := impact.amount if impact else 0.0
	var impact_mass := impact.impact_mass_kg if impact and is_finite(impact.impact_mass_kg) else 0.0
	var impact_type := impact.type if impact else MedicalEnums.DamageType.FALL
	_player.die(death_type, impact_direction, impact_energy, impact_mass, impact_type)
	_logger.info("HealthSystem", "Medical death (%s)" % MedicalEnums.DeathCause.keys()[cause])
	medically_died.emit(death_type, impact_direction)


func _resolve_death_type(cause: MedicalEnums.DeathCause, dir: Vector3) -> PlayerRagdollSystem.DeathType:
	if cause != MedicalEnums.DeathCause.CATASTROPHIC_BRAIN_INJURY or dir.is_zero_approx():
		return PlayerRagdollSystem.DeathType.GENERIC
	if _player.stance_controller and _player.stance_controller.get_stance_value() > 0.5:
		return PlayerRagdollSystem.DeathType.CROUCHING_HEADSHOT
	return PlayerRagdollSystem.DeathType.FRONT_HEADSHOT if dir.dot(_player.global_basis.z) > 0.0 \
		else PlayerRagdollSystem.DeathType.BACK_HEADSHOT


# 私有 — 死亡/复活生命周期 ─────────────────────────────────

## 死亡：销毁全部 hitbox。布娃娃启动后 Ragdoll 层的 PhysicalBone3D 接管命中检测，
## HitResolver 按骨骼名映射部位；同时避免两套碰撞体在同一层重叠。
func _on_player_died() -> void:
	if not _is_dead:
		_death_cause = MedicalEnums.DeathCause.EXTERNAL
	_set_patient_state(false, false, MedicalEnums.HealthState.DEAD)
	_set_consciousness_level(0.0)
	_destroy_hitboxes()

# 私有 — 模型加载与 Hitbox 创建 ────────────────────────────

## 接收 model_loaded 信号后，触发 hitbox 创建流程。
func _on_model_loaded(_model: Node3D) -> void:
	_create_hitboxes()


## 为 Mixamo 骨架的关键骨骼创建 BodyHitbox（Area3D + CollisionShape3D）。
## 骨骼→部位映射：Head→HEAD，Spine1/Spine2→TORSO，LeftArm→LEFT_UPPER_ARM，以此类推。
## 形状参数来自 HitboxConfig；每个 hitbox 挂在对应骨骼的 BoneAttachment3D 下。
func _create_hitboxes() -> void:
	# 模型热重载/复活时先清理旧 hitbox，防止 _hitboxes 残留失效引用或重复创建
	_destroy_hitboxes()

	if _is_dead:
		return
	if not _player or not _player.model_manager or not _player.model_manager.skeleton:
		_logger.warn("HealthSystem", "Cannot create hitboxes: skeleton not found")
		return

	var skeleton := _player.model_manager.skeleton

	# 获取碰撞体配置（优先使用 HealthConfig 中的配置，否则使用默认）
	var hitbox_cfg := _config.hitbox_config if _config.hitbox_config else HitboxConfig.new()

	# 骨骼名称 → 身体部位映射（使用实际骨骼名称：mixamorig_）
	# 扩展：躯干分为胸部和腹部，手臂和腿分为前后两段
	var bone_mapping: Dictionary = {
		"mixamorig_Head":        MedicalEnums.BodyPartId.HEAD,
		"mixamorig_Spine2":      MedicalEnums.BodyPartId.TORSO,
		"mixamorig_Spine1":      MedicalEnums.BodyPartId.TORSO,
		"mixamorig_LeftArm":     MedicalEnums.BodyPartId.LEFT_UPPER_ARM,
		"mixamorig_LeftForeArm": MedicalEnums.BodyPartId.LEFT_FOREARM,
		"mixamorig_RightArm":    MedicalEnums.BodyPartId.RIGHT_UPPER_ARM,
		"mixamorig_RightForeArm":MedicalEnums.BodyPartId.RIGHT_FOREARM,
		"mixamorig_LeftUpLeg":   MedicalEnums.BodyPartId.LEFT_THIGH,
		"mixamorig_LeftLeg":     MedicalEnums.BodyPartId.LEFT_CALF,
		"mixamorig_RightUpLeg":  MedicalEnums.BodyPartId.RIGHT_THIGH,
		"mixamorig_RightLeg":    MedicalEnums.BodyPartId.RIGHT_CALF,
	}

	# 为每个部位创建碰撞盒
	for bone_name: String in bone_mapping:
		var part_id: MedicalEnums.BodyPartId = bone_mapping[bone_name]
		var bone_idx := skeleton.find_bone(bone_name)
		if bone_idx < 0:
			_logger.warn("HealthSystem", "Bone not found: " + bone_name)
			continue

		# 创建 BoneAttachment3D 作为 hitbox 的父节点
		var bone_attach := BoneAttachment3D.new()
		bone_attach.bone_name = bone_name
		bone_attach.name = "Hitbox_" + bone_name.replace("mixamorig_", "")
		skeleton.add_child(bone_attach)

		# 创建 BodyHitbox（Area3D）
		var hitbox := BodyHitbox.new()
		var shape := hitbox_cfg.create_shape_for_bone(bone_name, part_id)
		hitbox.setup(part_id, shape, hitbox_cfg.debug_color)
		hitbox.name = "Hitbox_" + MedicalEnums.BodyPartId.keys()[part_id]

		# 应用局部位置和旋转偏移（按骨骼名称）
		hitbox.position = hitbox_cfg.get_offset_for_bone(bone_name)
		hitbox.rotation_degrees = hitbox_cfg.get_rotation_for_bone(bone_name)

		bone_attach.add_child(hitbox)

		# P2：为锚定在该骨骼上的内部结构创建可视化网格（H 键切换显示，
		# 用于目视校准 AnatomyConfig 的几何位置）
		for s in _anatomy.get_structures_for_bone(bone_name):
			var structure := s as AnatomyStructure
			hitbox.add_anatomy_debug_mesh(
				structure.start_point, structure.end_point, structure.radius,
				_anatomy_debug_color(structure.type)
			)

		_hitboxes.append(hitbox)

## 内部结构可视化配色：器官红、骨骼白、血管深红
func _anatomy_debug_color(type: MedicalEnums.StructureType) -> Color:
	match type:
		MedicalEnums.StructureType.ORGAN:
			return Color(1.0, 0.25, 0.25, 0.55)
		MedicalEnums.StructureType.BONE:
			return Color(0.95, 0.95, 0.85, 0.55)
		MedicalEnums.StructureType.MAJOR_VESSEL:
			return Color(0.75, 0.0, 0.12, 0.7)
	return Color(1, 1, 1, 0.5)


## 销毁全部 hitbox 及其 BoneAttachment3D 父节点，并清空引用列表
func _destroy_hitboxes() -> void:
	for hitbox in _hitboxes:
		if not is_instance_valid(hitbox):
			continue
		var attach := hitbox.get_parent()
		if attach is BoneAttachment3D:
			attach.queue_free()
		else:
			hitbox.queue_free()
	_hitboxes.clear()


# ── 调试接口（仅供 Debug 构建控制台指令使用）────────────────

## 直接注入一个伤口，用于测试出血/死亡流程。
## bleed_override < 0 时按软组织规则自动分类（P2：调试注入无伤道信息，
## 不会自动产生动脉出血；需要动脉测试请显式指定 ARTERIAL）。
func debug_add_wound(part: MedicalEnums.BodyPartId, severity: float, bleed_override: int = -1) -> void:
	if _is_dead or not vitals:
		return
	var region := vitals.get_region(part)
	if not region:
		return
	var w := Wound.new()
	w.wound_id = vitals.allocate_wound_id()
	w.body_part = part
	w.type = MedicalEnums.WoundType.PENETRATING
	w.severity = severity
	w.bleed_rate = (bleed_override as MedicalEnums.BleedRate) if bleed_override >= 0 else _classify_soft_tissue_bleed(severity)
	w.is_packable = w.bleed_rate >= MedicalEnums.BleedRate.VENOUS
	w.pain_contribution = severity * 0.5
	region.add_wound(w)
	wound_added.emit(w)
	bleeding_changed.emit(vitals.total_bleed_rate())
	_evaluate_state(0.0)


## 直接设置血量百分比（0.0–1.0），由生理状态机处理后果。
func debug_set_blood_pct(pct: float) -> void:
	if _is_dead or not vitals:
		return
	vitals.blood_volume_ml = clampf(pct, 0.0, 1.0) * vitals.max_blood_volume_ml
	blood_changed.emit(vitals.get_blood_pct())
	_update_perfusion(0.0)
	_evaluate_state(0.0)


## 清除全部伤口及 P2 结构伤情（器官损伤/骨折/呼吸惩罚）
## （不恢复已流失的血量；如需满血用 debug_set_blood_pct(1.0)）
func debug_clear_wounds() -> void:
	if not vitals:
		return
	for part_id: int in vitals.regions:
		var region := vitals.regions[part_id] as BodyRegion
		region.wounds.clear()
		region.organ_damage.clear()
		region.fractured_bones.clear()
		region.splinted_bones.clear()
	_recompute_respiration(0.0)
	bleeding_changed.emit(0.0)
	_evaluate_state(0.0)
