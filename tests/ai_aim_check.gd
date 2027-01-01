extends Node


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var map := (load("res://assets/map/TestMap.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(map)
	var floor := StaticBody3D.new()
	var collision := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(500.0, 1.0, 500.0)
	collision.shape = box
	floor.add_child(collision)
	map.add_child(floor)
	floor.global_position.y = -0.5
	await get_tree().process_frame
	var player := map.get_node("CharacterBody3D") as BasePlayer
	var manager := map.get_node("AIPlayerManager") as AIPlayerManager
	manager.auto_brain = false
	var bot := manager.add_ai_player("AimCheck", BasePlayer.Faction.UA, Vector3(60.0, 1.0, 60.0), true)
	for i in 180:
		if bot.is_ai_runtime_ready():
			break
		await get_tree().process_frame
	if not _check(bot.is_ai_runtime_ready() and bot.weapon_manager.current_weapon != null, "staggered AI model and loadout initialization completes"):
		return
	var brain := AIPlayerBrain.new()
	add_child(brain)
	brain.bot = bot
	var camera := bot.camera_controller
	var spine := bot.spine_aim_controller
	bot.rotation.y = 0.7
	for i in 120:
		if bot.is_on_floor():
			break
		await get_tree().physics_frame
	if not _check(bot.is_on_floor(), "bot is grounded for the turn-in-place check"):
		return
	if not _check(absf(camera.get_body_yaw_offset()) < 0.0001, "spawn/body rotation cannot leave a stale AI view"):
		return

	var original_yaw := bot.rotation.y
	var goal := Basis(Vector3.UP, original_yaw + deg_to_rad(160.0)) * Vector3.FORWARD
	brain.aim_at_direction(goal)
	if not _check(is_equal_approx(bot.rotation.y, original_yaw) \
			and absf(angle_difference(original_yaw, camera.get_view_yaw())) <= deg_to_rad(2.6), "a look input cannot snap the body or view"):
		return
	var played_turn := false
	for i in 150:
		var previous_yaw := bot.rotation.y
		brain.aim_at_direction(goal)
		await get_tree().physics_frame
		played_turn = played_turn or bot.turn_controller.is_turning()
		if not _check(absf(angle_difference(previous_yaw, bot.rotation.y)) <= deg_to_rad(2.6), "body turn advances at a bounded rate"):
			return
	if not _check(played_turn and brain.get_aim_direction().dot(goal) > 0.999 \
			and absf(camera.get_body_yaw_offset()) <= deg_to_rad(41.0), "large look input plays a turn-in-place clip and converges"):
		return

	for height in [5.0, -5.0]:
		await _look_toward(brain, brain.get_aim_direction().slide(Vector3.UP).normalized() * 10.0 + Vector3.UP * height)
		spine.process_aim(1.0, true)
		var expected_pitch := atan2(height, 10.0)
		if not _check(absf(camera.get_vertical_angle() - expected_pitch) < 0.0001, "AI view retains target elevation"):
			return
		if not _check(absf(spine._modifier.pitch_radians - expected_pitch) < 0.001, "target elevation reaches spine aim"):
			return
		if not _check(absf(bot.rotation.x) < 0.0001 and absf(bot.rotation.z) < 0.0001, "aiming keeps the character capsule upright"):
			return

	# The default aim provider must steer the coherent aim, not only the body transform.
	var profile := AIProfile.new()
	profile.aim_error_degrees = 3.0
	var aim := AISimpleAim.new()
	aim.begin_aim(brain, player)
	for i in 8:
		aim.update_aim(brain, player, profile, 0.016)
		aim.on_shot_fired(brain)
		if not _check(absf(camera.get_body_yaw_offset()) <= deg_to_rad(85.1), "aim provider respects the player view limit"):
			return
		if not _check(absf(bot.rotation.x) < 0.0001 and absf(bot.rotation.z) < 0.0001, "aim provider keeps the capsule upright"):
			return

	# Observe the actual rendered weapon after the spine/attachment modifier chain.
	# A correct command alone is insufficient if it never moves the muzzle.
	var weapon := bot.weapon_manager.current_weapon
	var samples := {}
	bot.ik_rig.arms_processed.connect(
		func(): samples["direction"] = weapon._get_muzzle_direction()
	)
	var forward := brain.get_aim_direction().slide(Vector3.UP).normalized()
	await _look_toward(brain, forward)
	spine.process_aim(1.0, true)
	for i in 3:
		await get_tree().process_frame
	if not _check(samples.has("direction"), "weapon direction is sampled after pose modification"):
		return
	var level_direction: Vector3 = samples.direction
	await _look_toward(brain, forward + Vector3.UP * 0.5)
	spine.process_aim(1.0, true)
	for i in 3:
		await get_tree().process_frame
	var elevated_direction: Vector3 = samples.direction
	if not _check(elevated_direction.y > level_direction.y + 0.1, "elevated aim raises the actual muzzle direction"):
		return
	var destination := bot.global_position + forward * 10.0 + Vector3.UP * 3.0
	for i in 30:
		brain.move_to(destination, profile, 1.0 / 60.0)
		await get_tree().physics_frame
	brain.stop()
	if not _check(absf(camera.get_vertical_angle()) < 0.0001, "navigation restores a level heading"):
		return

	var local_view := player.camera_controller.get_view_yaw()
	if not _check(not player.set_ai_aim_direction(Vector3.RIGHT), "AI commands cannot take over a local player"):
		return
	if not _check(is_equal_approx(local_view, player.camera_controller.get_view_yaw()), "local view is unchanged"):
		return
	if not _check(not bot.set_ai_aim_direction(Vector3.ZERO), "zero aim does not reset heading"):
		return
	bot.is_ragdolled = true
	if not _check(not bot.set_ai_aim_direction(Vector3.RIGHT), "ragdoll ignores aim commands"):
		return
	bot.is_ragdolled = false
	await _look_toward(brain, Vector3.UP)
	spine.process_aim(1.0, true)
	if not _check(is_equal_approx(spine._modifier.pitch_radians, deg_to_rad(spine._config.max_look_up_degrees)), "vertical aim respects spine limit"):
		return
	print("ai_aim_check=ok muzzle_y_delta=%.3f" % (elevated_direction.y - level_direction.y))
	map.queue_free()
	await get_tree().process_frame
	get_tree().quit(0)


func _look_toward(brain: AIPlayerBrain, direction: Vector3) -> void:
	for i in 60:
		brain.aim_at_direction(direction)
		await get_tree().physics_frame


func _check(condition: bool, message: String) -> bool:
	if condition:
		return true
	push_error(message)
	get_tree().quit(1)
	return false
