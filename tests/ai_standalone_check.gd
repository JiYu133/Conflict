extends Node

## Bots spawned like the console's "bot add" (AIPlayerManager only, no encounter):
##   1. each gets a standalone brain once loaded;
##   2. a lone bot patrols its spawn point instead of standing still;
##   3. two enemy bots in sight of each other fight and land hits.
## Run: godot --headless --path . --fixed-fps 60 tests/ai_standalone_check.tscn


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var map := (load("res://assets/map/TestMap.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(map)
	# Own flat floor: the map's terrain is authored content that may be missing.
	var floor := StaticBody3D.new()
	var shape := CollisionShape3D.new()
	shape.shape = BoxShape3D.new()
	(shape.shape as BoxShape3D).size = Vector3(500, 1, 500)
	floor.add_child(shape)
	map.add_child(floor)
	floor.global_position = Vector3(0, -0.5, 0)
	await get_tree().process_frame
	var player := map.get_node("CharacterBody3D") as BasePlayer
	player.global_position = Vector3(150, 1, 150)
	var manager := map.get_node("AIPlayerManager") as AIPlayerManager

	var loner := manager.add_ai_player("Loner", BasePlayer.Faction.UA, Vector3(60, 1, 60), true)
	var blue := manager.add_ai_player("Blue", BasePlayer.Faction.UA, Vector3(-40, 1, -80), true)
	var red := manager.add_ai_player("Red", BasePlayer.Faction.RU, Vector3(-40, 1, -100), true)
	red.rotation.y = PI
	# Bots load one by one and may start fighting before the last brain exists,
	# so count hits from spawn.
	var hits := {"count": 0}
	for bot in [blue, red]:
		bot.health_system.damage_taken.connect(func(_info): hits.count += 1)
	for i in 600:
		if manager.get_brain(loner) and manager.get_brain(blue) and manager.get_brain(red):
			break
		await get_tree().process_frame
	if not _check(manager.get_brain(loner) and manager.get_brain(blue) and manager.get_brain(red), "every console bot gets a standalone brain"):
		return
	var loner_start := loner.global_position
	var loner_activities := {}
	var patrolled := 0.0
	var stationary_frames := 0
	var longest_pause := 0
	var previous_yaw := loner.rotation.y
	for i in 60 * 15:
		await get_tree().physics_frame
		loner_activities[manager.get_brain(loner).activity] = true
		var offset := loner.global_position - loner_start
		patrolled = maxf(patrolled, Vector2(offset.x, offset.z).length())
		var still := not loner.movement_controller.has_horizontal_motion() \
			and absf(angle_difference(previous_yaw, loner.rotation.y)) < 0.001
		stationary_frames = stationary_frames + 1 if still else 0
		if patrolled > 1.0:
			longest_pause = maxi(longest_pause, stationary_frames)
		previous_yaw = loner.rotation.y
	print("loner activities: ", loner_activities.keys())
	if not _check(patrolled > 1.0, "lone bot patrols (moved %.1f m)" % patrolled):
		return
	if not _check(longest_pause >= 60 and loner_activities.size() == 1, "the lone bot stays in Patrol and stands still at a waypoint"):
		return
	if not _check(hits.count > 0, "enemy bots fight and land hits"):
		return
	print("ai_standalone_check=ok patrolled=%.1fm hits=%d blue=%s red=%s" % [
		patrolled, hits.count,
		MedicalEnums.HealthState.keys()[blue.health_system.get_state()],
		MedicalEnums.HealthState.keys()[red.health_system.get_state()]])
	get_tree().quit(0)


func _check(condition: bool, message: String) -> bool:
	if condition:
		return true
	push_error(message)
	get_tree().quit(1)
	return false
