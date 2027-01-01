class_name AIPlayerBrain
extends Node

## Senses and motor layer of one AIPlayer. The LimboAI behaviour tree decides
## *what* to do; this node only knows *how*: perception, navigation, weapon
## handling and squad information. It holds no decision state of its own.
##
## Behaviour tree tasks (classes/bot/limbo/tasks) reach it through the agent's
## "ai_player_brain" metadata, see AIBT.brain_of(). Every tick the tree's
## SenseEnvironment task calls update_perception() + write_blackboard(), so the
## rest of the tree only reads blackboard variables (see BLACKBOARD VARIABLES).

const DEFAULT_BEHAVIOR_TREE_PATH := "res://assets/config/ai/trees/ai_default_behavior_tree.tres"
# Heights above the BasePlayer origin, which is the capsule centre (~0.9 m above
# the floor when standing), measured from the head / upper torso hitboxes.
const EYE_HEIGHT := 0.6
const CHEST_HEIGHT := 0.3
const HIT_ENGAGEMENT_TIME := 3.0
const HIT_FALLBACK_TIME := 6.0
const HIT_FALLBACK_DISTANCE := 7.0

## BLACKBOARD VARIABLES written by write_blackboard():
##   target: BasePlayer               current enemy (null when none)
##   has_target / target_visible / target_in_range / target_reacted: bool
##   has_enemy_memory: bool           a target or a fresh squad report exists
##   target_position / last_known_enemy_position: Vector3
##   objective_position / extraction_position / rally_position: Vector3
##   at_objective / at_extraction / retreat_order / is_suppressing: bool
##   has_command / command_ignores_enemies: bool
##   weapon_malfunction / needs_reload / is_incapacitated: bool
##   fall_back_after_hit: bool / hit_fallback_position: Vector3

var bot: BasePlayer
var ai_config: AIConfig
var squad: AISquadCommander
var navigation: AINavigationService
var rescue_medical: MedicalTreatmentComponent
var default_profile: AIProfile
var combat_profile: AIProfile
var suppress_profile: AIProfile
var retreat_profile: AIProfile
var bt_player: BTPlayer
var target: BasePlayer
var target_acquired_time := -INF
## Aim provider of the running AimAtTarget task, notified by FireAtTarget.
var active_aim: AIAimProvider
## Name of the behaviour tree action that last started; debug display only.
var activity := "idle"

var _target_visible := false
var _sight_timer := 0.0
var _encounter_controller: WeakRef
var _own_collider_rids: Array[RID] = []
var _last_known_enemy_position := Vector3.ZERO
var _last_known_enemy_time := -INF
var _action_owner: BTTask
var _fire_owner: BTTask
var _pending_hit: DamageInfo
var _hit_engagement_time := 0.0
var _hit_fallback_time := 0.0
var _hit_fallback_position := Vector3.ZERO
var _last_hostile_hit_time := -INF
var _accept_hit_events := false


func initialize(
	new_bot: BasePlayer,
	new_squad: AISquadCommander,
	nav: AINavigationService,
	config: AIConfig = null,
	encounter_config: EncounterConfig = null
) -> void:
	bot = new_bot
	squad = new_squad
	navigation = nav
	rescue_medical = bot.get_node_or_null("MedicalTreatment") as MedicalTreatmentComponent
	if not rescue_medical:
		rescue_medical = MedicalTreatmentComponent.new()
		rescue_medical.name = "MedicalTreatment"
		bot.add_child(rescue_medical)
		rescue_medical.initialize(bot, encounter_config)
	# Let the behavior tree interrupt a rescue before physics advances it.
	rescue_medical.process_physics_priority = 10
	if bot.health_system:
		bot.health_system.damage_taken.connect(_on_damage_taken)
	bot.revived.connect(_clear_hit_response)
	_load_config(config)
	_create_behavior_tree()


func apply_profile(profile: AIProfile) -> void:
	if not profile:
		return
	default_profile = profile.sanitized()
	combat_profile = default_profile
	suppress_profile = default_profile
	retreat_profile = default_profile


## Replaces the runtime decision package without recreating the AIPlayer.
## Character visuals and equipped weapons are spawn-time concerns, so they are
## intentionally left untouched while behavior profiles and LimboAI are swapped.
func apply_config(config: AIConfig) -> void:
	if not config or not bot or not is_instance_valid(bot):
		return
	shutdown()
	if bt_player and is_instance_valid(bt_player):
		bt_player.queue_free()
	bt_player = null
	_load_config(config)
	_create_behavior_tree()


func shutdown() -> void:
	_accept_hit_events = false
	if bt_player and is_instance_valid(bt_player):
		bt_player.set_active(false)
		var instance := bt_player.get_bt_instance()
		if instance and instance.get_root_task():
			instance.get_root_task().abort()
	_action_owner = null
	_fire_owner = null
	_clear_hit_response()
	cleanup_action_state()


func set_ai_active(active: bool) -> void:
	if not active:
		shutdown()
	elif is_instance_valid(bt_player):
		_accept_hit_events = true
		bt_player.set_active(true)


func _exit_tree() -> void:
	if is_instance_valid(rescue_medical):
		rescue_medical.cancel_treatment(&"ai_removed")
		rescue_medical.release_casualty()


func get_profile(context: StringName) -> AIProfile:
	match context:
		&"combat":
			return combat_profile
		&"suppress":
			return suppress_profile
		&"retreat":
			return retreat_profile
	return default_profile


func _load_config(config: AIConfig) -> void:
	ai_config = config
	default_profile = config.get_profile("calm") if config else null
	if not default_profile:
		default_profile = AIProfile.new()
	combat_profile = config.get_profile("combat") if config else null
	if not combat_profile:
		combat_profile = default_profile
	suppress_profile = config.get_profile("suppress") if config else null
	if not suppress_profile:
		suppress_profile = combat_profile
	retreat_profile = config.get_profile("retreat") if config else null
	if not retreat_profile:
		retreat_profile = default_profile
	default_profile = default_profile.sanitized()
	combat_profile = combat_profile.sanitized()
	suppress_profile = suppress_profile.sanitized()
	retreat_profile = retreat_profile.sanitized()


func _create_behavior_tree() -> void:
	if not bot or not is_instance_valid(bot):
		return
	bot.set_meta("ai_player_brain", self)
	bt_player = BTPlayer.new()
	bt_player.name = "LimboBTPlayer"
	bt_player.agent_node = NodePath("..")
	bt_player.update_mode = BTPlayer.PHYSICS
	# Runtime-spawned players have no owner; without a hint LimboAI refuses to
	# instantiate the tree ("Failed to detect scene root").
	bt_player.set_scene_root_hint(bot)
	if ai_config and ai_config.behavior_tree:
		bt_player.behavior_tree = ai_config.behavior_tree
	else:
		bt_player.behavior_tree = load(DEFAULT_BEHAVIOR_TREE_PATH) as BehaviorTree
	bot.add_child(bt_player)
	_accept_hit_events = true


# --- Perception ---------------------------------------------------------------

## Refreshes target selection and visibility. Called once per tick by the
## SenseEnvironment task; full scans are throttled by sight_check_interval.
func update_perception(delta: float) -> void:
	if is_incapacitated():
		_target_visible = false
		_clear_hit_response()
		return
	var now := _now()
	if target and not is_threat(target):
		target = null
	_sight_timer -= delta
	if _sight_timer <= 0.0:
		_scan_for_enemy(now)
		_sight_timer = combat_profile.sight_check_interval
	if not target and _has_nearby_enemy_report(now):
		var reported := squad.blackboard.enemy_actor
		if is_threat(reported):
			target = reported
			target_acquired_time = now
			_last_known_enemy_position = squad.blackboard.last_visible_enemy_position
			_last_known_enemy_time = squad.blackboard.enemy_timestamp
	_target_visible = target != null and can_see(target)
	if _target_visible and target:
		_last_known_enemy_position = target.global_position
		_last_known_enemy_time = now
	elif target and now - _last_known_enemy_time > combat_profile.target_memory_time:
		var shared_is_fresh := _has_nearby_enemy_report(now)
		if not shared_is_fresh:
			target = null
			target_acquired_time = -INF
			if squad:
				squad.blackboard.expire_enemy(now, combat_profile.target_memory_time)
	elif squad:
		squad.blackboard.expire_enemy(now, combat_profile.target_memory_time)
	_update_hit_response(delta, now)


func _has_nearby_enemy_report(now: float) -> bool:
	if not squad:
		return false
	var info := squad.blackboard
	return info.has_fresh_enemy(now, combat_profile.target_memory_time) \
		and bot.global_position.distance_to(info.enemy_position) <= combat_profile.broadcast_radius


func write_blackboard(blackboard: Blackboard) -> void:
	var now := _now()
	var has_target := target != null and is_instance_valid(target)
	var info := squad.blackboard if squad else null
	var objective := squad.objective_position if squad else bot.global_position
	var extraction := squad.extraction_position if squad else bot.global_position
	var shared_last_known := info.last_visible_enemy_position if info else Vector3.ZERO
	var last_known := _last_known_enemy_position if _last_known_enemy_position != Vector3.ZERO else shared_last_known
	var target_position := last_known if has_target and not _target_visible else (target.global_position if has_target else shared_last_known)
	var rally := info.rally_position if info and info.rally_position != Vector3.ZERO else extraction
	var command := info.squad_command if info else AIBlackboard.SquadCommand.NONE
	var answering_hit := _hit_engagement_time > 0.0 and _target_visible

	blackboard.set_var(&"target", target if has_target else null)
	blackboard.set_var(&"has_target", has_target)
	blackboard.set_var(&"target_visible", has_target and _target_visible)
	blackboard.set_var(&"target_in_range", has_target and bot.global_position.distance_to(target_position) <= combat_profile.weapon_distance)
	blackboard.set_var(&"target_reacted", has_target and now - target_acquired_time >= combat_profile.reaction_time)
	blackboard.set_var(&"has_enemy_memory", has_target or _has_nearby_enemy_report(now))
	blackboard.set_var(&"target_position", target_position)
	blackboard.set_var(&"last_known_enemy_position", last_known if last_known != Vector3.ZERO else target_position)
	blackboard.set_var(&"objective_position", objective)
	blackboard.set_var(&"extraction_position", extraction)
	blackboard.set_var(&"rally_position", rally)
	var objective_radius := _objective_arrival_distance(default_profile)
	blackboard.set_var(&"objective_radius", objective_radius)
	blackboard.set_var(&"at_objective", _ground_distance_to(objective) <= objective_radius)
	blackboard.set_var(&"at_extraction", _ground_distance_to(extraction) <= retreat_profile.arrival_distance)
	blackboard.set_var(&"retreat_order", info != null and info.retreat_order)
	blackboard.set_var(&"is_suppressing", squad != null and squad.is_covering(bot))
	blackboard.set_var(&"has_command", command != AIBlackboard.SquadCommand.NONE)
	blackboard.set_var(&"command_ignores_enemies", command == AIBlackboard.SquadCommand.FALL_BACK \
			or (command == AIBlackboard.SquadCommand.MOVE_TO_OBJECTIVE and not answering_hit))
	blackboard.set_var(&"weapon_malfunction", weapon_has_malfunction())
	blackboard.set_var(&"needs_reload", weapon_needs_reload())
	blackboard.set_var(&"is_incapacitated", is_incapacitated())
	blackboard.set_var(&"fall_back_after_hit", _hit_fallback_time > 0.0)
	blackboard.set_var(&"hit_fallback_position", _hit_fallback_position)


## Drops the current target and the squad's report, ending a search.
func forget_enemy() -> void:
	target = null
	_target_visible = false
	_last_known_enemy_position = Vector3.ZERO
	_last_known_enemy_time = -INF
	if squad:
		squad.blackboard.expire_enemy(_now(), combat_profile.target_memory_time, true)


func is_threat(actor: BasePlayer) -> bool:
	return is_instance_valid(actor) and actor.can_act_physically()


func can_see(actor: BasePlayer) -> bool:
	var world := bot.get_world_3d()
	if not world or not actor:
		return false
	var query := PhysicsRayQueryParameters3D.create(
		get_eye_position(), get_target_aim_point(actor), PhysicsLayers.BALLISTIC_TARGETS)
	# The eye sits inside the bot's own ragdoll bones and weapon. Any own collider
	# the ray meets is remembered and skipped from then on.
	for attempt in 4:
		query.exclude = _get_visibility_exclusions()
		var hit := world.direct_space_state.intersect_ray(query)
		if hit.is_empty():
			return true
		var collider: Object = hit.get("collider", null)
		if _belongs_to_actor(collider, actor):
			return true
		if not _belongs_to_actor(collider, bot):
			return false
		_own_collider_rids.append(hit.get("rid"))
	return false


func within_fov(actor: BasePlayer) -> bool:
	var direction := actor.global_position - bot.global_position
	direction.y = 0.0
	if direction.length_squared() < 0.01:
		return true
	var view_forward := -bot.camera_controller.get_view_basis().z if bot.camera_controller else -bot.global_basis.z
	return rad_to_deg(view_forward.angle_to(direction)) <= combat_profile.field_of_view_degrees * 0.5


func get_eye_position() -> Vector3:
	return bot.global_position + Vector3.UP * EYE_HEIGHT


## Default point to aim at on an actor (upper chest).
func get_target_aim_point(actor: BasePlayer) -> Vector3:
	return actor.global_position + Vector3.UP * CHEST_HEIGHT


func _scan_for_enemy(now: float) -> void:
	var best: BasePlayer
	var best_distance := combat_profile.perception_distance
	for actor in _get_known_actors():
		if actor == bot or actor.faction == bot.faction or not is_threat(actor):
			continue
		var distance := bot.global_position.distance_to(actor.global_position)
		if distance > best_distance or not within_fov(actor):
			continue
		if not can_see(actor):
			continue
		best = actor
		best_distance = distance
	if best:
		if target != best:
			target_acquired_time = now
		target = best
		_last_known_enemy_position = best.global_position
		_last_known_enemy_time = now
		if squad:
			squad.blackboard.publish_enemy_spotted(bot, best, best.global_position, 1.0, now)
	elif target and squad and not can_see(target):
		squad.blackboard.publish_enemy_lost(bot, target.global_position, now)


## Encounter actors when an EncounterController exists, otherwise everyone the
## AIPlayerManager knows about (sandbox maps such as TestMap).
func _get_known_actors() -> Array[BasePlayer]:
	var result: Array[BasePlayer] = []
	var controller := _find_encounter_controller()
	if controller:
		for actor in controller.get_actors():
			if actor is BasePlayer:
				result.append(actor as BasePlayer)
		return result
	var manager := bot.get_parent() as AIPlayerManager
	if manager:
		result.append_array(manager.get_ai_players())
		var player := manager.get_player()
		if player:
			result.append(player)
	return result


func _find_encounter_controller() -> Node:
	var cached: Node = _encounter_controller.get_ref() if _encounter_controller else null
	if is_instance_valid(cached):
		return cached
	var scene := get_tree().current_scene
	var found := scene.find_child("EncounterController", true, false) if scene else null
	if found and found.has_method("get_actors"):
		_encounter_controller = weakref(found)
		return found
	return null


func rescue_is_unsafe() -> bool:
	var now := _now()
	return is_incapacitated() or _target_visible or _hit_engagement_time > 0.0 \
		or _hit_fallback_time > 0.0 or now - _last_hostile_hit_time < HIT_ENGAGEMENT_TIME \
		or _has_nearby_enemy_report(now)


func get_rescue_candidates() -> Array[BasePlayer]:
	return _get_known_actors()


func get_open_rescue_extraction_zone() -> EncounterZone:
	var encounter := _find_encounter_controller() as EncounterController
	if encounter and int(bot.faction) == encounter.config.player_faction \
			and encounter.get_match_state() == EncounterRules.MatchState.EXTRACTION_OPEN:
		return encounter.extraction_zone
	return null


func _get_visibility_exclusions() -> Array[RID]:
	var exclusions: Array[RID] = [bot.get_rid()]
	exclusions.append_array(_own_collider_rids)
	if bot.health_system:
		exclusions.append_array(bot.health_system.get_hitbox_rids())
	return exclusions


func _belongs_to_actor(candidate: Object, actor: BasePlayer) -> bool:
	var node := candidate as Node
	while node:
		if node == actor:
			return true
		node = node.get_parent()
	return false


# --- Movement and view --------------------------------------------------------

## Moves toward the destination through player locomotion. A sprint request is
## honoured only when the profile allows it. Returns true on arrival.
func move_to(destination: Vector3, profile: AIProfile, delta: float, sprint := false, arrival_override := 0.0) -> bool:
	var arrival := arrival_override if arrival_override > 0.0 else profile.arrival_distance
	if _ground_distance_to(destination) <= arrival:
		stop()
		return true
	var direction := navigation.get_direction(bot, destination, delta, profile.replan_interval) if navigation else (destination - bot.global_position).normalized()
	direction.y = 0.0
	if direction == Vector3.ZERO:
		stop()
		return false
	direction = direction.normalized()
	aim_at_direction(direction, delta)
	var movement_config := bot.player_config.movement_config if bot.player_config else null
	var turn_threshold := movement_config.turn_trigger_angle_degrees if movement_config else 40.0
	# Turn in place for large changes before sending forward movement input.
	if (bot.turn_controller and bot.turn_controller.is_turning()) \
			or rad_to_deg((-bot.global_basis.z).angle_to(direction)) > maxf(45.0, turn_threshold + 5.0):
		stop()
		return false
	bot.set_ai_input(direction, sprint and profile.sprint_when_retreating)
	return false


func _ground_distance_to(position: Vector3) -> float:
	var offset := position - bot.global_position
	return Vector2(offset.x, offset.z).length()


func stop() -> void:
	bot.clear_ai_input()


## LimboAI can tick a higher-priority action before aborting the old one.
func begin_action(task: BTTask) -> void:
	_action_owner = task
	activity = task.get_task_name()
	_reset_action_inputs()


func end_action(task: BTTask) -> void:
	if _action_owner != task:
		return
	_action_owner = null
	_reset_action_inputs()


func begin_fire(task: BTTask) -> void:
	_fire_owner = task


func end_fire(task: BTTask) -> void:
	if _fire_owner == task:
		_fire_owner = null
		release_trigger()


func _reset_action_inputs() -> void:
	if not bot or not is_instance_valid(bot):
		return
	stop()
	release_weapon()
	set_stance(false)


func cleanup_action_state() -> void:
	_reset_action_inputs()
	if active_aim:
		active_aim.end_aim(self)
		active_aim = null


## Diagnostic contract for regression checks and the LimboAI debug panel.
func is_action_state_clean() -> bool:
	if not bot or not is_instance_valid(bot):
		return true
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	return active_aim == null \
			and (not bot.movement_controller or not bot.movement_controller.is_ai_input_active()) \
			and (not bot.weapon_manager or not bot.weapon_manager.is_aiming) \
			and (not weapon or not weapon.trigger_held)


func face(position: Vector3, delta: float = 1.0 / 60.0) -> void:
	aim_at_direction(position - bot.global_position, delta)


## Points body yaw and view pitch along a world direction. Aim providers use this.
func aim_at_direction(direction: Vector3, delta: float = 1.0 / 60.0, speed_degrees: float = 150.0) -> bool:
	return bot.set_ai_aim_direction(direction, delta, speed_degrees)


## The current view direction, including the offset while the body turns.
func get_aim_direction() -> Vector3:
	if not bot.camera_controller:
		return -bot.global_basis.z
	var camera := bot.camera_controller
	return -camera.get_view_basis().z * cos(camera.get_vertical_angle()) + Vector3.UP * sin(camera.get_vertical_angle())


## Where the equipped weapon's bore starts, or the eye when unarmed.
func get_muzzle_position() -> Vector3:
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	return weapon._get_muzzle_position() if weapon else get_eye_position()


## Where the equipped weapon's bore actually points after the pose chain, or
## Vector3.ZERO when unarmed. Can differ from get_aim_direction().
func get_muzzle_direction() -> Vector3:
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	return weapon._get_muzzle_direction() if weapon else Vector3.ZERO


func set_stance(crouching: bool) -> void:
	bot.set_ai_stance(crouching)


# --- Weapon -------------------------------------------------------------------
# AIPlayer only supplies the same trigger/aim input as a player. The equipped
# weapon keeps its authored fire mode, cadence, ammo and malfunction behaviour;
# AI never creates bullets or applies damage.

func pull_trigger() -> void:
	if is_incapacitated() or not bot.weapon_manager:
		return
	bot.set_ai_fire_input(false)
	bot.weapon_manager.set_aiming(true)
	bot.set_ai_fire_input(true)


func release_trigger() -> void:
	if bot.weapon_manager:
		bot.set_ai_fire_input(false)


func set_aiming(aiming: bool) -> void:
	if bot.weapon_manager and (not aiming or not is_incapacitated()):
		bot.weapon_manager.set_aiming(aiming)


func is_aim_pose_ready() -> bool:
	return bot.camera_controller != null and bot.camera_controller.get_ads_progress() >= 1.0


func release_weapon() -> void:
	if bot.weapon_manager:
		bot.set_ai_fire_input(false)
		bot.weapon_manager.set_aiming(false)


func reload_weapon() -> void:
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	if weapon and not is_incapacitated() and not weapon.is_reloading:
		bot.weapon_manager.reload()


func clear_malfunction() -> void:
	if not is_incapacitated() and bot.weapon_manager:
		bot.weapon_manager.attempt_malfunction_clearance()


func weapon_needs_reload() -> bool:
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	if not weapon:
		return false
	var total := weapon.get_current_magazine_count() + weapon.get_reserve_ammo_count()
	var capacity := maxi(weapon.ammo_component.get_capacity(), 1) if weapon.ammo_component else 1
	return not weapon.has_chambered_round() and total <= 0 or weapon.get_current_magazine_count() <= int(float(capacity) * combat_profile.minimum_ammo_ratio) and weapon.get_reserve_ammo_count() > 0


func weapon_has_malfunction() -> bool:
	var weapon := bot.weapon_manager.current_weapon if bot.weapon_manager else null
	return weapon != null and weapon.malfunction_component != null and weapon.malfunction_component.has_malfunction()


# --- Health -------------------------------------------------------------------

func _on_damage_taken(info: DamageInfo) -> void:
	if not _accept_hit_events:
		return
	if not info or not is_finite(info.amount) or info.amount <= 0.0:
		return
	var attacker := _get_damage_actor(info.source)
	if attacker:
		if attacker == bot or attacker.faction == bot.faction:
			return
	elif info.type not in [MedicalEnums.DamageType.BULLET, MedicalEnums.DamageType.FRAGMENT,
			MedicalEnums.DamageType.EXPLOSION]:
		return
	# HealthSystem evaluates critical/unconscious state after emitting the hit.
	# Make the decision on the next behavior tick, not inside the signal.
	_pending_hit = info
	_last_hostile_hit_time = _now()


func _update_hit_response(delta: float, now: float) -> void:
	if is_incapacitated():
		_clear_hit_response()
		return
	_hit_engagement_time = maxf(0.0, _hit_engagement_time - delta)
	if _hit_fallback_time > 0.0:
		_hit_fallback_time = maxf(0.0, _hit_fallback_time - delta)
		if _ground_distance_to(_hit_fallback_position) <= retreat_profile.arrival_distance:
			_hit_fallback_time = 0.0
		# Keep one destination while moving rather than restarting on each hit.
		_pending_hit = null
		return
	var hit := _pending_hit
	_pending_hit = null
	if not hit:
		return
	var attacker := _get_damage_actor(hit.source)
	if is_threat(attacker) and _can_answer_hit(attacker):
		if attacker != target:
			target_acquired_time = now
		target = attacker
		_target_visible = true
		_last_known_enemy_position = attacker.global_position
		_last_known_enemy_time = now
		_sight_timer = combat_profile.sight_check_interval
		_hit_engagement_time = HIT_ENGAGEMENT_TIME
		return
	_hit_engagement_time = 0.0
	_hit_fallback_position = _pick_hit_fallback_position(hit.direction)
	_hit_fallback_time = HIT_FALLBACK_TIME


func _can_answer_hit(attacker: BasePlayer) -> bool:
	if bot.health_system.get_state() == MedicalEnums.HealthState.CRITICAL:
		return false
	if _ground_distance_to(attacker.global_position) > combat_profile.weapon_distance:
		return false
	if not bot.weapon_manager:
		return false
	var weapon := bot.weapon_manager.current_weapon
	var has_ammo := weapon and (weapon.has_chambered_round() or weapon.get_current_magazine_count() > 0 \
			or weapon.get_reserve_ammo_count() > 0)
	return has_ammo and can_see(attacker)


func _pick_hit_fallback_position(incoming: Vector3) -> Vector3:
	var away := incoming.slide(Vector3.UP) if incoming.is_finite() else Vector3.ZERO
	if squad:
		var rally := squad.blackboard.rally_position
		var destination := rally if rally != Vector3.ZERO else squad.extraction_position
		var offset := (destination - bot.global_position).slide(Vector3.UP)
		if offset.length() > retreat_profile.arrival_distance and (away.is_zero_approx() or offset.dot(away) > 0.0):
			return destination
	if away.is_zero_approx():
		away = bot.global_basis.z.slide(Vector3.UP)
	return bot.global_position + away.normalized() * HIT_FALLBACK_DISTANCE


func _get_damage_actor(source: Node) -> BasePlayer:
	var node := source
	while is_instance_valid(node):
		if node is BasePlayer:
			return node as BasePlayer
		node = node.get_parent()
	return null


func _clear_hit_response() -> void:
	_pending_hit = null
	_hit_engagement_time = 0.0
	_hit_fallback_time = 0.0
	_last_hostile_hit_time = -INF


func is_incapacitated() -> bool:
	return not is_instance_valid(bot) or not bot.can_act_physically()


func _objective_arrival_distance(profile: AIProfile) -> float:
	# Aggressive units keep pushing deeper into the objective area before
	# switching to patrol.
	return maxf(profile.arrival_distance, profile.return_to_objective_distance * lerpf(1.0, 0.55, profile.aggression))


func _now() -> float:
	return Time.get_ticks_msec() / 1000.0


func _on_damage_taken(info: DamageInfo) -> void:
	if not _accept_hit_events:
		return
	if not info or not is_finite(info.amount) or info.amount <= 0.0:
		return
	var attacker := _get_damage_actor(info.source)
	if attacker:
		if attacker == bot or attacker.faction == bot.faction:
			return
	elif info.type not in [MedicalEnums.DamageType.BULLET, MedicalEnums.DamageType.FRAGMENT,
			MedicalEnums.DamageType.EXPLOSION]:
		return
	# HealthSystem evaluates critical/unconscious state after emitting the hit.
	# Make the decision on the next behavior tick, not inside the signal.
	_pending_hit = info


func _update_hit_response(delta: float, now: float) -> void:
	if is_incapacitated():
		_clear_hit_response()
		return
	_hit_engagement_time = maxf(0.0, _hit_engagement_time - delta)
	if _hit_fallback_time > 0.0:
		_hit_fallback_time = maxf(0.0, _hit_fallback_time - delta)
		if _hit_range_to(_hit_fallback_position) <= retreat_profile.arrival_distance:
			_hit_fallback_time = 0.0
		# Keep one destination while moving rather than restarting on each hit.
		_pending_hit = null
		return
	var hit := _pending_hit
	_pending_hit = null
	if not hit:
		return
	var attacker := _get_damage_actor(hit.source)
	if is_threat(attacker) and _can_answer_hit(attacker):
		if attacker != target:
			target_acquired_time = now
		target = attacker
		_target_visible = true
		_sight_timer = combat_profile.sight_check_interval
		_hit_engagement_time = HIT_ENGAGEMENT_TIME
		return
	_hit_engagement_time = 0.0
	_hit_fallback_position = _pick_hit_fallback_position(hit.direction)
	_hit_fallback_time = HIT_FALLBACK_TIME


func _can_answer_hit(attacker: BasePlayer) -> bool:
	if bot.health_system.get_state() == MedicalEnums.HealthState.CRITICAL:
		return false
	if _hit_range_to(attacker.global_position) > combat_profile.weapon_distance:
		return false
	if not bot.weapon_manager:
		return false
	var weapon := bot.weapon_manager.current_weapon
	var has_ammo := weapon and (weapon.has_chambered_round() or weapon.get_current_magazine_count() > 0 \
			or weapon.get_reserve_ammo_count() > 0)
	return has_ammo and can_see(attacker)


func _pick_hit_fallback_position(incoming: Vector3) -> Vector3:
	var away := incoming.slide(Vector3.UP) if incoming.is_finite() else Vector3.ZERO
	if squad:
		var rally := squad.blackboard.rally_position
		var destination := rally if rally != Vector3.ZERO else squad.extraction_position
		var offset := (destination - bot.global_position).slide(Vector3.UP)
		if offset.length() > retreat_profile.arrival_distance and (away.is_zero_approx() or offset.dot(away) > 0.0):
			return destination
	if away.is_zero_approx():
		away = bot.global_basis.z.slide(Vector3.UP)
	return bot.global_position + away.normalized() * HIT_FALLBACK_DISTANCE


func _hit_range_to(position: Vector3) -> float:
	return (position - bot.global_position).slide(Vector3.UP).length()


func _get_damage_actor(source: Node) -> BasePlayer:
	var node := source
	while is_instance_valid(node):
		if node is BasePlayer:
			return node as BasePlayer
		node = node.get_parent()
	return null


func _clear_hit_response() -> void:
	_pending_hit = null
	_hit_engagement_time = 0.0
	_hit_fallback_time = 0.0
