class_name Projectile
extends RefCounted

const ENVIRONMENT_IMPACT_EFFECT = preload("res://classes/combat/environment_impact_effect.gd")
const SUPPRESSION := preload("res://classes/combat/projectile_suppression.gd")

# ============================================================
# 瞬时 hitscan 回退发射器
# 功能：从枪口发射射线，计算命中，构建 DamageInfo 交给目标 HealthSystem。
# 使用 RefCounted 避免 Node 开销；fire_hitscan() 同步执行。
# 真实飞行弹道由 BallisticProjectileSystem 承担。
# ============================================================

## 发射一发 hitscan 射线
## origin: 射线起点世界坐标（应使用枪口位置）
## target_dir: 枪口决定的弹头飞行方向（归一化）
## config: 武器配置（提供 bullet_mass_g 和 muzzle_velocity）
## source: 开火的武器节点（用于 DamageInfo.source）
## world: World3D 引用（用于射线查询）
## exclude: 射线忽略的 RID 列表（射手自身的胶囊体与 hitbox，防止自伤）
static func fire_hitscan(
	origin: Vector3,
	target_dir: Vector3,
	config: BarrelConfig,
	source: Node,
	world: World3D,
	exclude: Array[RID] = [],
	spread_degrees: float = 0.0
) -> void:
	# 弹道参数
	if not config:
		GlobalLogger.warn("Projectile", "fire_hitscan() 缺少 BarrelConfig（未装枪管？），未开火")
		return
	var mass_kg: float = config.bullet_mass_g / 1000.0
	var velocity: float = config.muzzle_velocity
	if config.charge_variation > 0.0:
		velocity *= 1.0 + randf_range(-config.charge_variation, config.charge_variation)
	var energy: float = Ballistics.kinetic_energy(mass_kg, velocity)

	# 射线查询（最大 2000m）
	# 射线检测环境、移动胶囊、伤害 hitbox 和布娃娃骨骼。
	# 墙体等环境命中在先时子弹被阻挡，不能隔墙伤人
	var shot_direction := _apply_random_spread(target_dir.normalized(), spread_degrees)
	var query := PhysicsRayQueryParameters3D.create(
		origin,
		origin + shot_direction * 2000.0,
		PhysicsLayers.BALLISTIC_TARGETS,
		exclude
	)
	query.collide_with_areas = true
	query.collide_with_bodies = true

	var space_state := world.direct_space_state
	if not space_state:
		GlobalLogger.warn("Projectile", "Cannot get direct_space_state from world")
		return

	var result := space_state.intersect_ray(query)
	var collider: Object = result.get("collider", null)
	var player_node := find_player(collider)
	var targets := SUPPRESSION.collect_targets(source, world, exclude)
	SUPPRESSION.record_segment(targets, space_state, origin, result.get("position", query.to), player_node)
	SUPPRESSION.finish_shot(targets)
	if result.is_empty():
		return

	if not collider:
		return

	# 向上寻找 BasePlayer；命中环境（墙/地面）时子弹在此终止
	if not player_node:
		var surface := BallisticProjectileSystem.get_surface_config(collider)
		ENVIRONMENT_IMPACT_EFFECT.spawn(
			source.get_tree().current_scene if is_instance_valid(source) else null,
			result.get("position", Vector3.ZERO),
			result.get("normal", -shot_direction),
			shot_direction,
			ENVIRONMENT_IMPACT_EFFECT.ImpactKind.STOP,
			energy,
			surface.material_name
		)
		return
	if not player_node.has_node("HealthSystem"):
		GlobalLogger.warn("Projectile", "Hit player has no HealthSystem")
		return

	# 构建 DamageInfo 并提交
	var info := HitResolver.resolve(
		result, energy, MedicalEnums.DamageType.BULLET, source, shot_direction
	)
	info.impact_velocity = velocity
	info.impact_mass_kg = mass_kg
	var health_system := player_node.get_node("HealthSystem") as HealthSystem
	health_system.apply_damage(info)


## 从碰撞体向上查找 BasePlayer 节点（供 hitscan 与 BallisticProjectileSystem 共用）
static func find_player(node: Object) -> BasePlayer:
	var current := node as Node
	while current:
		if current is BasePlayer:
			return current as BasePlayer
		current = current.get_parent()
	return null


static func _apply_random_spread(direction: Vector3, spread_degrees: float) -> Vector3:
	if spread_degrees <= 0.0:
		return direction
	var right := direction.cross(Vector3.UP)
	if right.length_squared() < 0.000001:
		right = direction.cross(Vector3.RIGHT)
	right = right.normalized()
	var up := right.cross(direction).normalized()
	var angle := deg_to_rad(spread_degrees) * sqrt(randf())
	var phase := randf() * TAU
	return (direction + right * cos(phase) * angle + up * sin(phase) * angle).normalized()
