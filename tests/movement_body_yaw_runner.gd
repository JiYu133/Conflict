extends Node

## Regression check for view-aligned locomotion, backward movement,
## and independent spine aim when body and view temporarily diverge.
## Run: godot --headless --path . res://tests/movement_body_yaw_runner.tscn

const PLAYER_SCENE := "res://assets/map/test_map.tscn"
const EPSILON := 0.01


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var results: Dictionary = {}
	var packed := load(PLAYER_SCENE) as PackedScene
	if not packed:
		_finish({"scene_loaded": false})
		return
	results["scene_loaded"] = true

	var map := packed.instantiate()
	# The grass scatter preview is unrelated to these physics checks.
	var grass_scatter := map.get_node_or_null("ScatterGrassTrial")
	if grass_scatter:
		grass_scatter.free()
	add_child(map)
	# The test map's terrain asset has no collision in headless runs, so provide
	# a simple floor for the player's normal physics and turn-controller paths.
	var floor_body := StaticBody3D.new()
	var floor_shape := CollisionShape3D.new()
	var floor_box := BoxShape3D.new()
	floor_box.size = Vector3(100.0, 1.0, 100.0)
	floor_shape.shape = floor_box
	floor_body.add_child(floor_shape)
	floor_body.position.y = -0.5
	map.add_child(floor_body)
	var player: Node = _find_player(map)
	if player:
		player.global_position = Vector3(0.0, 3.0, 0.0)
	for _frame in 120:
		await get_tree().physics_frame
		if player and player.is_on_floor():
			break
	results["player_on_floor"] = player != null and player.is_on_floor()
	if not player:
		_finish(results)
		return
	for _frame in 30:
		await get_tree().physics_frame

	var camera = player.get("camera_controller")
	var look = player.get("look_controller")
	var spine = player.get("spine_aim_controller")
	var turn = player.get("turn_controller")
	var animation = player.get("animation_controller")
	results["controllers_ready"] = camera != null and look != null and spine != null \
			and turn != null and animation != null
	if not results["controllers_ready"]:
		_finish(results)
		return

	await _check_sprint_and_gait(player, results)
	await _check_stamina_recovery(player, results)
	await _check_ai_paces(player, results)

	# Strafing makes the lower body follow horizontal velocity while the spine
	# keeps the upper body aligned with the view.
	look.set_base_yaw(0.0)
	player.rotation.y = 0.0
	player.velocity = Vector3.RIGHT
	turn.sync_moving_body_yaw(1.0)
	var body_yaw := float(player.rotation.y)
	results["body_follows_lateral_velocity"] = absf(
		angle_difference(body_yaw, -PI * 0.5)
	) < EPSILON
	spine.process_aim(1.0)
	var lateral_spine_yaw := float(spine.get("_current_yaw"))
	results["upper_body_keeps_view_during_lateral_move"] = absf(lateral_spine_yaw) > EPSILON

	# Explicitly create a turn lag so independent spine aiming is exercised.
	player.rotation.y = deg_to_rad(35.0)
	spine.process_aim(1.0)
	var spine_yaw := float(spine.get("_current_yaw"))
	var spine_config: SpineAimConfig = spine.get("_config")
	var max_yaw := deg_to_rad(spine_config.max_look_yaw_degrees)
	var expected_yaw := clampf(float(camera.get_body_yaw_offset()), -max_yaw, max_yaw) * spine_config.influence
	results["upper_body_keeps_aim_offset"] = absf(spine_yaw) > EPSILON \
			and absf(spine_yaw - expected_yaw) < EPSILON

	# Backward velocity lies outside the configured velocity-follow threshold.
	# The root remains view-aligned so the locomotion BlendSpace selects its
	# backward animation rather than turning the character around.
	player.rotation.y = 0.0
	player.velocity = Vector3.BACK
	turn.sync_moving_body_yaw(1.0)
	var backward_body_yaw := float(player.rotation.y)
	results["backward_keeps_view_facing_body"] = absf(angle_difference(backward_body_yaw, 0.0)) < EPSILON
	results["backward_velocity_is_not_used_for_body_yaw"] = absf(angle_difference(backward_body_yaw, 0.0)) < EPSILON

	# A sharp turn while moving should follow the actual velocity without lag.
	player.velocity = Vector3(1.0, 0.0, 0.5)
	player.rotation.y = 0.0
	look.set_base_yaw(0.0)
	turn.sync_moving_body_yaw(0.25)
	var moving_turn_body_yaw := float(player.rotation.y)
	results["moving_turn_follows_actual_velocity"] = absf(
		angle_difference(moving_turn_body_yaw, atan2(-player.velocity.x, -player.velocity.z))
	) < EPSILON
	results["moving_turn_does_not_trigger_in_place_turn"] = not turn.is_turning()

	# A large view/body mismatch must interrupt locomotion and keep the turn
	# active even though horizontal velocity remains non-zero.
	turn.call("_cancel_turn")
	player.rotation.y = 0.0
	player.velocity = Vector3.FORWARD
	look.set_base_yaw(deg_to_rad(150.0))
	animation.call("_transition", PlayerAnimationController.State.WALK)
	turn.call("_try_start_turn")
	var forced_snapshot: Dictionary = turn.get_debug_snapshot()
	results["fast_moving_turn_is_forced"] = bool(forced_snapshot.get("turning", false)) \
			and bool(forced_snapshot.get("forced_turning", false))
	turn.call("_process_turn", 0.01)
	results["forced_turn_survives_locomotion"] = turn.is_turning()

	# Turn clips are filtered to leg tracks. Spine and arm tracks stay on the
	# base pose so weapon aim remains controlled by SpineAim/hand IK.
	results["turn_filter_includes_leg"] = bool(animation.call(
			"_is_turn_lower_body_path", NodePath("Skeleton3D:mixamorig_LeftUpLeg")
	))
	results["turn_filter_excludes_spine"] = not bool(animation.call(
			"_is_turn_lower_body_path", NodePath("Skeleton3D:mixamorig_Spine2")
	))
	results["turn_filter_excludes_arms"] = not bool(animation.call(
			"_is_turn_lower_body_path", NodePath("Skeleton3D:mixamorig_RightArm")
	))
	turn.call("_cancel_turn")
	look.set_base_yaw(deg_to_rad(75.0))
	player.rotation.y = 0.0
	player.velocity = Vector3.ZERO
	turn.call("_on_landed")
	results["landing_queues_body_yaw_blend"] = turn.get("_yaw_blend_remaining") > 0.0
	player.is_ragdolled = true
	turn.call("_physics_process", 0.1)
	results["ragdoll_cancels_landing_yaw_blend"] = is_zero_approx(player.rotation.y) \
			and is_zero_approx(turn.get("_yaw_blend_remaining"))
	player.is_ragdolled = false

	map.queue_free()
	_finish(results)


func _check_sprint_and_gait(player: BasePlayer, results: Dictionary) -> void:
	var movement := player.movement_controller
	var stamina_system := player.stamina_system
	var config := player.player_config.movement_config
	var tree := player.model_manager.animation_tree
	var gait_path := PlayerAnimationController.PARAM_GROUND_GAIT
	var midpoint_speed := lerpf(config.walk_speed, config.sprint_speed, 0.5)
	results["gait_blend_center_comes_from_walk_and_sprint"] = is_zero_approx(
			float(player.animation_controller.call("_get_ground_gait_blend", midpoint_speed)))

	Input.action_press("move_forward")
	for _frame in 45:
		await get_tree().physics_frame
	results["default_pace_walks"] = not movement.is_sprinting() and is_equal_approx(movement.get_max_speed(), config.walk_speed)
	results["default_gait_walks"] = float(tree.get(gait_path)) < -0.85
	results["full_stamina_stays_full_while_walking"] = is_equal_approx(stamina_system.stamina, stamina_system.max_stamina)

	Input.action_press("sprint")
	for _frame in 2:
		await get_tree().physics_frame
	results["sprint_starts_with_held_input"] = movement.is_sprinting()
	Input.action_release("sprint")
	for _frame in 2:
		await get_tree().physics_frame
	results["short_tap_returns_to_walk"] = not movement.is_sprinting() \
			and is_equal_approx(movement.get_max_speed(), config.walk_speed)

	Input.action_press("sprint")
	var stamina_before_sprint := stamina_system.stamina
	var accelerated_through_run := false
	for _frame in 105:
		await get_tree().physics_frame
		accelerated_through_run = accelerated_through_run or absf(float(tree.get(gait_path))) < 0.25
	results["holding_shift_targets_sprint_speed"] = movement.is_sprinting() \
			and is_equal_approx(movement.get_max_speed(), config.sprint_speed)
	results["sprint_blends_through_run"] = accelerated_through_run and float(tree.get(gait_path)) > 0.6
	results["sprinting_consumes_stamina"] = stamina_system.stamina < stamina_before_sprint

	Input.action_release("sprint")
	var stamina_after_sprint := stamina_system.stamina
	var decelerated_through_run := false
	for _frame in 105:
		await get_tree().physics_frame
		decelerated_through_run = decelerated_through_run or absf(float(tree.get(gait_path))) < 0.25
		if _frame == 1:
			results["release_immediately_targets_walk_speed"] = not movement.is_sprinting() \
					and is_equal_approx(movement.get_max_speed(), config.walk_speed)
			results["walking_recovers_stamina_without_idle_delay"] = stamina_system.stamina > stamina_after_sprint
	results["release_blends_back_through_run"] = decelerated_through_run and float(tree.get(gait_path)) < -0.85

	Input.action_press("sprint")
	for _frame in 2:
		await get_tree().physics_frame
	var sprinting_before_crouch := movement.is_sprinting()
	player.stance_controller.transition_to_stance(1.0)
	results["crouch_request_immediately_ends_sprint"] = sprinting_before_crouch and not movement.is_sprinting()
	for _frame in 2:
		await get_tree().physics_frame
	results["held_shift_does_not_restart_sprint_during_crouch"] = not movement.is_sprinting()
	Input.action_release("sprint")
	player.stance_controller.set_stance(0.0)
	Input.action_release("move_forward")
	for _frame in 30:
		await get_tree().physics_frame


func _check_stamina_recovery(player: BasePlayer, results: Dictionary) -> void:
	var stamina_system := player.stamina_system
	var stamina_config := player.player_config.stamina_config
	var breath_samples: Array[float] = []
	var record_breath := func(intensity: float) -> void: breath_samples.append(intensity)
	stamina_system.breath_intensity_changed.connect(record_breath)

	# Enough stamina to enter sprint from a walk, but only for a few ticks.
	stamina_system.stamina = 0.5
	Input.action_press("move_forward")
	Input.action_press("sprint")
	for _frame in 12:
		await get_tree().physics_frame
	results["exhaustion_ends_sprint_with_input_held"] = stamina_system.is_exhausted() \
			and not player.movement_controller.is_sprinting() and not stamina_system.allows_sprint()
	results["low_stamina_starts_breathing"] = not breath_samples.is_empty() and breath_samples[0] > 0.0
	Input.action_release("sprint")
	for _frame in 200:
		await get_tree().physics_frame
		if stamina_system.get_stamina_pct() >= stamina_config.breath_signal_threshold:
			break
	results["walking_recovers_from_exhaustion"] = not stamina_system.is_exhausted() and stamina_system.allows_sprint()
	results["recovery_stops_breathing"] = breath_samples.size() >= 2 and is_zero_approx(breath_samples[-1])
	stamina_system.breath_intensity_changed.disconnect(record_breath)
	Input.action_release("move_forward")
	for _frame in 20:
		await get_tree().physics_frame
	var stopped_stamina := stamina_system.stamina
	for _frame in 10:
		await get_tree().physics_frame
	results["idle_recovery_respects_delay"] = is_equal_approx(stamina_system.stamina, stopped_stamina)
	for _frame in 65:
		await get_tree().physics_frame
	results["idle_recovers_after_delay"] = stamina_system.stamina > stopped_stamina


func _check_ai_paces(player: BasePlayer, results: Dictionary) -> void:
	var bot := BasePlayer.new()
	bot.is_ai_player = true
	bot.controllable = false
	bot.player_config = PlayerConfig.new()
	bot.player_config.movement_config = player.player_config.movement_config
	bot.position = Vector3(12.0, 3.0, 0.0)
	add_child(bot)
	var movement := bot.movement_controller
	for _frame in 120:
		await get_tree().physics_frame
		if bot.is_on_floor():
			break
	bot.set_ai_input(Vector3.FORWARD)
	for _frame in 2:
		await get_tree().physics_frame
	results["ai_default_input_targets_walk_speed"] = not movement.is_sprinting() \
			and is_equal_approx(movement.get_max_speed(), bot.player_config.walk_speed)

	bot.set_ai_input(Vector3.FORWARD, true)
	for _frame in 2:
		await get_tree().physics_frame
	results["ai_can_request_sprint"] = movement.is_sprinting() \
			and is_equal_approx(movement.get_max_speed(), bot.player_config.sprint_speed)

	var stamina_after_sprint := bot.stamina_system.stamina
	bot.set_ai_input(Vector3.FORWARD)
	for _frame in 2:
		await get_tree().physics_frame
	results["ai_can_return_from_sprint_to_walk"] = not movement.is_sprinting() \
			and is_equal_approx(movement.get_max_speed(), bot.player_config.walk_speed)
	results["ai_non_sprint_movement_recovers_stamina"] = bot.stamina_system.stamina > stamina_after_sprint
	bot.queue_free()


func _find_player(node: Node) -> Node:
	var script: Variant = node.get_script()
	if script != null and String(script.resource_path).ends_with("base_player.gd") \
			and not bool(node.get("is_ai_player")):
		return node
	for child in node.get_children():
		var found := _find_player(child)
		if found:
			return found
	return null


func _finish(results: Dictionary) -> void:
	var passed := true
	for key in results:
		if results[key] != true:
			passed = false
	results["status"] = "passed" if passed else "failed"
	print(JSON.stringify({"status": results["status"], "results": results}))
	get_tree().quit(0 if passed else 1)
