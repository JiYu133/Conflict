extends Node

## End-to-end check of the LimboAI behaviour tree on real AIPlayers:
##   1. aim contract: FireAtTarget never shoots unless the AIAimProvider is ready;
##   2. walk, find and attack: a bot walks toward its objective, spots an enemy
##      that started out of sight range, aims and fires real rounds.
## Run: godot --headless --path . --fixed-fps 60 tests/ai_behavior_check.tscn

const DEFAULT_TREE := "res://assets/config/ai/trees/ai_default_behavior_tree.tres"
const AIM_TASK := "res://classes/bot/limbo/tasks/aim_at_target.gd"


class NeverReadyAim extends AIAimProvider:
	func update_aim(brain: AIPlayerBrain, target: BasePlayer, _profile: AIProfile, delta: float) -> bool:
		brain.face(brain.get_target_aim_point(target), delta)
		return false


var _manager: AIPlayerManager
var _navigation: AINavigationService


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var map := (load("res://assets/map/TestMap.tscn") as PackedScene).instantiate()
	var grass_scatter := map.get_node_or_null("ScatterGrassTrial")
	if grass_scatter:
		grass_scatter.free()
	get_tree().root.add_child(map)
	# Own flat floor: the map's terrain is authored content that may change or
	# be missing, and this check is about the AI, not the level.
	var floor := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	(shape.shape as BoxShape3D).size = Vector3(500, 1, 500)
	floor.add_child(shape)
	map.add_child(floor)
	floor.global_position = Vector3(0, -0.5, 0)
	await get_tree().process_frame
	# Park the local player far outside every bot's perception range.
	var player := map.get_node("CharacterBody3D") as BasePlayer
	player.global_position = Vector3(150, 1, 150)
	_manager = map.get_node("AIPlayerManager") as AIPlayerManager
	# This check builds its own brains; tests/ai_standalone_check covers auto_brain.
	_manager.auto_brain = false
	_navigation = AINavigationService.new()
	add_child(_navigation)

	# --- 1. Aim contract ------------------------------------------------------
	var shooter := await _spawn("Shooter", BasePlayer.Faction.UA, Vector3(-60, 1, -60), 0.0)
	var dummy := await _spawn("Dummy", BasePlayer.Faction.RU, Vector3(-60, 1, -75), 0.0)
	if not shooter or not dummy:
		return
	var blocked_config := AIConfig.new()
	blocked_config.behavior_tree = _tree_with_aim(NeverReadyAim.new())
	var shooter_brain := _make_brain(shooter, Vector3(-60, 0, -60), blocked_config)
	var ammo_before := _ammo(shooter)
	var seen := await _simulate([shooter_brain], 180)
	if not _check(_started(seen[0], "Aim At"), "bot reaches the aim task: %s" % [seen[0].keys()]):
		return
	if not _check(_ammo(shooter) == ammo_before, "no shot while the aim provider is not ready"):
		return
	if not _check(shooter.weapon_manager.is_aiming and shooter_brain.is_aim_pose_ready(), "bot raises the weapon before the first shot"):
		return
	var squad := shooter_brain.squad
	var original_objective := squad.objective_position
	squad.objective_position = shooter.global_position - shooter.global_basis.z * 8.0
	squad.blackboard.issue_command(AIBlackboard.SquadCommand.MOVE_TO_OBJECTIVE, null, squad.objective_position)
	await get_tree().physics_frame
	await get_tree().physics_frame
	if not _check(shooter_brain.activity == "Follow Squad Command" and shooter.movement_controller.is_ai_input_active() \
			and not shooter.weapon_manager.is_aiming and not shooter.weapon_manager.current_weapon.trigger_held,
			"ordered move interrupts aim and keeps the new move input on the first tick"):
		return
	squad.blackboard.clear_command()
	squad.objective_position = original_objective
	var default_config := AIConfig.new()
	default_config.behavior_tree = load(DEFAULT_TREE)
	shooter_brain.apply_config(default_config)
	if not _check(shooter_brain.is_action_state_clean(), "branch interruption clears movement, aim and trigger state"):
		return
	await _simulate([shooter_brain], 180)
	var contract_shots := ammo_before - _ammo(shooter)
	if not _check(contract_shots > 0, "default aim fires once lined up"):
		return
	shooter_brain.shutdown()
	_manager.remove_all_ai_players()
	await get_tree().physics_frame
	if not await _check_attack_decision(blocked_config):
		return
	_manager.remove_all_ai_players()
	await get_tree().physics_frame

	# --- 2. Walk, find and attack ---------------------------------------------
	# 40 m apart: beyond the default 32 m perception distance.
	var hunter := await _spawn("Hunter", BasePlayer.Faction.UA, Vector3(-40, 1, -80), 0.0)
	var guard := await _spawn("Guard", BasePlayer.Faction.RU, Vector3(-40, 1, -120), PI)
	if not hunter or not guard:
		return
	var start := hunter.global_position
	var hunter_brain := _make_brain(hunter, Vector3(-40, 0, -112), null)
	var guard_brain := _make_brain(guard, guard.global_position, null)
	var hunter_ammo := _ammo(hunter)
	var guard_ammo := _ammo(guard)
	var hits := {"count": 0}
	for bot in [hunter, guard]:
		bot.health_system.damage_taken.connect(func(_info): hits.count += 1)
	seen = await _simulate([hunter_brain, guard_brain], 60 * 20)
	var walked := start.distance_to(hunter.global_position)
	print("hunter activities: ", seen[0].keys())
	print("guard activities: ", seen[1].keys())
	if not _check(_started(seen[0], "Move To $objective_position"), "hunter walks to its objective"):
		return
	if not _check(walked > 5.0, "hunter actually moved (%.1f m)" % walked):
		return
	if not _check(_started(seen[0], "Aim At"), "hunter finds the guard and aims"):
		return
	var shots := (hunter_ammo - _ammo(hunter)) + (guard_ammo - _ammo(guard))
	if not _check(shots > 0, "the fight fires real rounds"):
		return
	if not _check(hits.count > 0, "bullets hit someone (%d shots)" % shots):
		return
	print("ai_behavior_check=ok contract_shots=%d walked=%.1fm fight_shots=%d hits=%d hunter=%s guard=%s" % [
		contract_shots, walked, shots, hits.count,
		MedicalEnums.HealthState.keys()[hunter.health_system.get_state()],
		MedicalEnums.HealthState.keys()[guard.health_system.get_state()]])
	get_tree().quit(0)


func _check_attack_decision(config: AIConfig) -> bool:
	var bot := await _spawn("Responder", BasePlayer.Faction.UA, Vector3(60, 1, -40), 0.0)
	var attacker := await _spawn("HitSource", BasePlayer.Faction.RU, Vector3(60, 1, -30), PI)
	if not bot or not attacker:
		return false
	var brain := _make_brain(bot, bot.global_position, config)
	await _simulate([brain], 3)
	if not _check(brain.target == null, "the attacker starts behind the bot's view"):
		return false
	var hit := DamageInfo.new()
	hit.amount = 80.0
	hit.direction = Vector3.FORWARD
	hit.source = attacker.weapon_manager.current_weapon
	bot.health_system.apply_damage(hit)
	var seen := await _simulate([brain], 150)
	if not _check(brain.target == attacker and _started(seen[0], "Aim At"),
			"a valid damage source behind the bot initiates the normal engagement branch"):
		return false

	# A hit without an identifiable attacker should move the bot, not give it
	# a target from information it never received.
	var start := bot.global_position
	hit.source = null
	bot.health_system.apply_damage(hit)
	seen = await _simulate([brain], 130)
	if not _check(_started(seen[0], "Move To $hit_fallback_position"),
			"unknown damage source selects individual fallback"):
		return false
	if not _check((bot.global_position - start).dot(hit.direction) > 1.0
			and not brain.squad.blackboard.retreat_order, "fallback moves the bot without ordering the squad to retreat"):
		return false
	brain.set_ai_active(false)
	brain.set_ai_active(true)
	bot.health_system.debug_set_blood_pct(0.5)
	if not _check(bot.health_system.get_state() == MedicalEnums.HealthState.CRITICAL,
			"critical-injury fixture remains conscious"):
		return false
	hit.source = attacker.weapon_manager.current_weapon
	hit.direction = (bot.global_position - attacker.global_position).normalized()
	bot.health_system.apply_damage(hit)
	seen = await _simulate([brain], 4)
	if not _check(_started(seen[0], "Move To $hit_fallback_position") and brain.can_see(attacker),
			"a critical bot falls back even when the attacker is visible"):
		return false
	brain.shutdown()
	return true


func _spawn(bot_name: String, faction: BasePlayer.Faction, position: Vector3, yaw: float) -> AIPlayer:
	var bot := _manager.add_ai_player(bot_name, faction, position, true)
	if not _check(bot != null, "spawn %s: %s" % [bot_name, _manager.last_error]):
		return null
	for i in 240:
		if bot.is_ai_runtime_ready():
			break
		await get_tree().process_frame
	if not _check(bot.is_ai_runtime_ready() and bot.weapon_manager.current_weapon != null, "%s loadout ready" % bot_name):
		return null
	bot.rotation.y = yaw
	return bot


func _check_attack_decision(config: AIConfig) -> bool:
	var bot := await _spawn("Responder", BasePlayer.Faction.UA, Vector3(60, 1, -40), 0.0)
	var attacker := await _spawn("HitSource", BasePlayer.Faction.RU, Vector3(60, 1, -30), PI)
	if not bot or not attacker:
		return false
	var brain := _make_brain(bot, bot.global_position, config)
	await _simulate([brain], 3)
	if not _check(brain.target == null, "the attacker starts behind the bot's view"):
		return false
	var hit := DamageInfo.new()
	hit.amount = 80.0
	hit.direction = Vector3.FORWARD
	hit.source = attacker.weapon_manager.current_weapon
	bot.health_system.apply_damage(hit)
	var seen := await _simulate([brain], 150)
	if not _check(brain.target == attacker and _started(seen[0], "Aim At"),
			"a valid damage source behind the bot initiates the normal engagement branch"):
		return false

	# A hit without an identifiable attacker should move the bot, not give it
	# a target from information it never received.
	var start := bot.global_position
	hit.source = null
	bot.health_system.apply_damage(hit)
	seen = await _simulate([brain], 130)
	if not _check(_started(seen[0], "Move To $hit_fallback_position"),
			"unknown damage source selects individual fallback"):
		return false
	if not _check((bot.global_position - start).dot(hit.direction) > 1.0
			and not brain.squad.blackboard.retreat_order, "fallback moves the bot without ordering the squad to retreat"):
		return false
	brain.set_ai_active(false)
	brain.set_ai_active(true)
	bot.health_system.debug_set_blood_pct(0.5)
	if not _check(bot.health_system.get_state() == MedicalEnums.HealthState.CRITICAL,
			"critical-injury fixture remains conscious"):
		return false
	hit.source = attacker.weapon_manager.current_weapon
	hit.direction = (bot.global_position - attacker.global_position).normalized()
	bot.health_system.apply_damage(hit)
	seen = await _simulate([brain], 4)
	if not _check(_started(seen[0], "Move To $hit_fallback_position") and brain.can_see(attacker),
			"a critical bot falls back even when the attacker is visible"):
		return false
	brain.shutdown()
	return true


func _make_brain(bot: AIPlayer, objective: Vector3, config: AIConfig) -> AIPlayerBrain:
	var squad := AISquadCommander.new()
	squad.initialize(int(bot.faction), objective, objective)
	squad.add_member(bot)
	var brain := AIPlayerBrain.new()
	add_child(brain)
	brain.initialize(bot, squad, _navigation, config)
	return brain


## Steps physics and records which actions each brain started.
func _simulate(brains: Array, frames: int) -> Array:
	var seen: Array = []
	for brain in brains:
		seen.append({})
	for i in frames:
		await get_tree().physics_frame
		for index in brains.size():
			seen[index][brains[index].activity] = true
	return seen


func _started(activities: Dictionary, prefix: String) -> bool:
	for name: String in activities:
		if name.begins_with(prefix):
			return true
	return false


func _tree_with_aim(provider: AIAimProvider) -> BehaviorTree:
	var tree := (load(DEFAULT_TREE) as BehaviorTree).clone()
	var pending: Array[BTTask] = [tree.get_root_task()]
	while not pending.is_empty():
		var task: BTTask = pending.pop_back()
		if task.get_script() and (task.get_script() as Script).resource_path == AIM_TASK:
			task.set(&"aim_provider", provider)
		for index in task.get_child_count():
			pending.append(task.get_child(index))
	return tree


func _ammo(bot: BasePlayer) -> int:
	var weapon := bot.weapon_manager.current_weapon
	return weapon.get_current_magazine_count() + weapon.get_reserve_ammo_count() + (1 if weapon.has_chambered_round() else 0)


func _check(condition: bool, message: String) -> bool:
	if condition:
		return true
	push_error(message)
	get_tree().quit(1)
	return false
