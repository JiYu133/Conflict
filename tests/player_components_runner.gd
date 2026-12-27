extends Node

## Integration coverage for component wiring, UI ownership and scene changes.
var failures := 0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var scene := load("res://assets/map/TestMap.tscn") as PackedScene
	var map := scene.instantiate()
	add_child(map)
	await _frames(120)
	var player := map.get_node("CharacterBody3D") as BasePlayer
	await _test_lean(player, map)
	_check(player.ui_layer != null and player.weapon_feedback != null, "player components are assembled")
	for ui in [player.settings_menu, player.pause_menu, player.weapon_mod_menu, player.console_system]:
		_check(ui.get_parent() == player.ui_layer, "UI layer owns the menus")
	_check(player.get_node_or_null("MedicalTreatment") == player.medical_treatment_component,
		"encounter medical node path is preserved")
	_check(player.settings_service.get_value("graphics/magnified_scope_mode") != null,
		"migrated service retains current optics settings")
	# Deployment moves the preloaded map out of the tree before making it current.
	remove_child(map)
	add_child(map)
	await _test_fire_mode_input(player)
	_test_weapon_feedback(player)
	await _test_console_commands(player)
	await _test_menu_input(player)

	var bot := BasePlayer.new()
	bot.is_ai_player = true
	map.add_child(bot)
	_check(bot.ui_layer == null and bot.settings_menu == null and bot.medical_treatment_component == null,
		"AI composition does not create local UI")
	_check(bot.weapon_feedback != null, "AI composition includes weapon feedback")
	bot.queue_free()

	_check(RadialMenuService.open("fire_mode"), "first player's fire-mode wheel opens")
	# Instantiate the next scene before releasing the old scene, as can happen
	# during transitions. Old UI teardown must not clear the new registration.
	var next_map := scene.instantiate()
	add_child(next_map)
	var next_player := next_map.get_node("CharacterBody3D") as BasePlayer
	map.queue_free()
	await _frames(120)
	_check(RadialMenuService.get("_player") == next_player, "old UI preserves the new radial owner")
	_check(RadialMenuService.open("fire_mode"), "new wheel provider survives old scene teardown")
	# Unload while a wheel is open to exercise mouse ownership and callback cleanup.
	next_map.queue_free()
	await _frames(3)
	_check(not RadialMenuService.is_open() and RadialMenuService.get("_player") == null,
		"scene unload closes the wheel and releases its player")
	var wheels: Dictionary = RadialMenuService.get("_wheels")
	_check(not wheels.has("fire_mode") and not wheels.has("medical") and not wheels.has("squad_command"),
		"scene unload removes callbacks to freed player components")
	print(JSON.stringify({"status": "passed" if failures == 0 else "failed", "failed": failures}))
	get_tree().quit(0 if failures == 0 else 1)


func _test_lean(player: BasePlayer, map: Node3D) -> void:
	var lean := player.lean_controller
	var config := player.player_config.lean_config
	var max_angle := deg_to_rad(config.max_angle_degrees)
	var settle_time := config.max_angle_degrees / minf(config.lean_speed_degrees, config.return_speed_degrees) + 10.0 / config.angular_response
	var camera := player.camera_controller.get_active_camera()
	var head: BoneAttachment3D = player.camera_controller.get("_bone_attachment")
	player.movement_controller.set_physics_process(false)
	player.model_manager.animation_tree.active = false
	var neutral_head := head.global_position

	_send_key(KEY_E, true)
	await _frames(5)
	var normal_angle := lean.applied_angle
	_check(normal_angle > 0.0 and normal_angle < max_angle, "holding E starts leaning over multiple frames")
	await get_tree().create_timer(settle_time).timeout
	_check(is_equal_approx(lean.applied_angle, max_angle), "holding E reaches the configured right angle")
	_check(absf(rad_to_deg(camera.global_rotation.z + lean.applied_angle)) < 0.2,
		"camera banks by the same angle as the spine")
	_send_key(KEY_E, false)
	await _frames(3)
	_check(lean.applied_angle > 0.0 and lean.applied_angle < max_angle,
		"releasing E starts a smooth return")
	_send_key(KEY_ALT, true)
	var returning_angle := lean.applied_angle
	await _frames(8)
	_check(is_equal_approx(lean.applied_angle, returning_angle), "Alt locks the angle during return")
	_send_key(KEY_ALT, false)
	await get_tree().create_timer(settle_time).timeout
	_check(is_zero_approx(lean.applied_angle), "releasing Alt returns the player to neutral")

	_send_key(KEY_ALT, true)
	_send_key(KEY_Q, true, true)
	await _frames(5)
	var fine_angle := lean.applied_angle
	_check(fine_angle < 0.0 and absf(fine_angle) < normal_angle, "Alt reduces the Q/E adjustment speed")
	_send_key(KEY_Q, false, true)
	await _frames(10)
	_check(is_equal_approx(lean.applied_angle, fine_angle), "releasing Q while holding Alt preserves the angle")
	_send_key(KEY_Q, true, true)
	await _frames(6)
	var before_alt_release := lean.applied_angle
	_check(before_alt_release < fine_angle, "Q can continue adjusting while Alt is held")
	_send_key(KEY_ALT, false)
	await _frames(2)
	_check(lean.applied_angle > before_alt_release and lean.applied_angle < 0.0,
		"releasing Alt eases toward neutral even while Q remains held")
	_send_key(KEY_Q, false)
	await get_tree().create_timer(settle_time).timeout

	_send_key(KEY_E, true)
	await _frames(5)
	_send_key(KEY_ALT, true)
	_send_key(KEY_E, false)
	var locked_angle := lean.applied_angle
	await _frames(4)
	_check(is_equal_approx(lean.applied_angle, locked_angle), "Alt can lock an active lean")
	player.movement_controller._enter_sprint()
	await _frames(2)
	_check(lean.applied_angle > 0.0 and lean.applied_angle < locked_angle,
		"running interrupts a locked lean with a transition")
	_check(absf(rad_to_deg(camera.global_rotation.z + lean.applied_angle)) < 0.2,
		"camera follows the applied angle during a running interruption")
	await get_tree().create_timer(settle_time).timeout
	_check(is_zero_approx(lean.applied_angle), "running returns the player to neutral")
	player.movement_controller._exit_sprint()
	_send_key(KEY_ALT, false)
	await _frames(3)
	_check(is_zero_approx(lean.applied_angle), "ending a run does not restore the cancelled lock")

	await _test_lean_fatigue(player, config)
	_send_key(KEY_E, true)
	await get_tree().create_timer(settle_time).timeout
	var free_head := head.global_position
	var eye_before_wall := camera.global_position
	var right := player.global_basis.x.normalized()
	_check((free_head - neutral_head).dot(right) > 0.10, "lean moves the actual head")
	var wall := StaticBody3D.new()
	wall.collision_layer = PhysicsLayers.WORLD
	var wall_box := BoxShape3D.new()
	wall_box.size = Vector3(0.10, 0.36, 0.75)
	var wall_shape := CollisionShape3D.new()
	wall_shape.shape = wall_box
	wall.add_child(wall_shape)
	map.add_child(wall)
	wall.global_basis = player.global_basis.orthonormalized()
	wall.global_position = neutral_head + right * 0.235
	await get_tree().create_timer(0.25).timeout
	var near_side := wall.global_position - right * wall_box.size.x * 0.5
	var limited_head := head.global_position
	_check(lean.wall_limited and absf(rad_to_deg(lean.applied_angle)) < 18.0,
		"a wall limits a previously full lean")
	_check((near_side - limited_head).dot(right) >= 0.136 and
		(eye_before_wall - camera.global_position).dot(right) > 0.05 and
		(near_side - camera.global_position).dot(right) >= 0.096,
		"head and first-person camera pull back from the wall")
	_check(absf(rad_to_deg(camera.global_rotation.z + lean.applied_angle)) < 0.2,
		"camera keeps the wall-limited body angle")
	wall.queue_free()
	await get_tree().create_timer(settle_time).timeout
	_check(is_equal_approx(lean.applied_angle, max_angle),
		"lean resumes when wall clearance opens (%s/%s, wall limited: %s)" % [lean.applied_angle, max_angle, lean.wall_limited])
	_send_key(KEY_E, false)
	await get_tree().create_timer(settle_time).timeout
	player.model_manager.animation_tree.active = true
	player.movement_controller.set_physics_process(true)


func _test_lean_fatigue(player: BasePlayer, config: LeanConfig) -> void:
	var lean := player.lean_controller
	var recovery := maxf(config.recovery_time, config.repeat_window) + 0.1
	await get_tree().create_timer(recovery).timeout
	_send_key(KEY_E, true)
	await _frames(1)
	var initial_angle := lean.applied_angle
	await _frames(3)
	var normal_travel := lean.applied_angle - initial_angle
	_send_key(KEY_E, false)
	await get_tree().create_timer(recovery).timeout

	for _tap in 3:
		_send_key(KEY_E, true)
		_send_key(KEY_E, false)
		_send_key(KEY_Q, true)
		_send_key(KEY_Q, false)
		await _frames(1)
	_send_key(KEY_E, true)
	await _frames(1)
	initial_angle = lean.applied_angle
	await _frames(3)
	var slowed_travel := lean.applied_angle - initial_angle
	_check(slowed_travel > 0.0 and slowed_travel < normal_travel * 0.8,
		"rapid direction changes slow subsequent leaning")
	_send_key(KEY_E, false)
	await get_tree().create_timer(recovery).timeout
	_send_key(KEY_E, true)
	await _frames(1)
	initial_angle = lean.applied_angle
	await _frames(3)
	var recovered_travel := lean.applied_angle - initial_angle
	_check(absf(recovered_travel - normal_travel) < deg_to_rad(0.2), "lean speed recovers after a break")
	_send_key(KEY_E, false)
	await get_tree().create_timer(recovery).timeout


func _send_key(code: Key, pressed: bool, alt_pressed: bool = false) -> void:
	var event := InputEventKey.new()
	event.physical_keycode = code
	event.pressed = pressed
	event.alt_pressed = alt_pressed
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func _test_weapon_feedback(player: BasePlayer) -> void:
	var manager := player.weapon_manager
	var weapon := manager.current_weapon
	_check(weapon != null and weapon.recoil_component != null, "initial weapon is ready")
	if not weapon or not weapon.recoil_component:
		return
	weapon.recoil_component.apply_recoil(1.0)
	_check(not player.force_receiver.get("_recoil_states").is_empty(), "recoil reaches the feedback component")
	manager.load_and_equip(weapon.config)
	var replacement := manager.current_weapon
	_check(replacement != weapon, "weapon replacement creates a new instance")
	_check(player.force_receiver.get("_recoil_states").is_empty(), "weapon replacement clears previous recoil")
	_check(player.camera_controller.get_recoil_component() == replacement.recoil_component,
		"weapon replacement rebinds camera recoil")
	_check(player.ik_rig.get("_weapon") == replacement
		and player.weapon_presentation_controller.get("_weapon") == replacement,
		"weapon replacement rebinds both IK and the independent presentation rig")
	player.stamina_system.set_carry_weight(0.0)
	manager.weapon_stats_changed.emit()
	var expected_weight := replacement.get_total_weight() if replacement.config.weight_affects_movement else 0.0
	_check(is_equal_approx(player.stamina_system.get_carry_weight_kg(), expected_weight),
		"weapon stats changes update carry weight")
	player.force_receiver.clear_forces()
	player.is_ragdolled = true
	player.apply_weapon_recoil(replacement, {
		"linear_impulse_local": Vector3.BACK,
		"angular_impulse_local": Vector3.RIGHT,
	})
	_check(player.force_receiver.get("_recoil_states").is_empty(), "ragdoll lifecycle still blocks weapon recoil")
	player.is_ragdolled = false


func _test_console_commands(player: BasePlayer) -> void:
	var console := player.console_system
	_check(console._run_command("status", []).get("ok", false), "status command retains player access")
	_check(console._run_command("help", ["giveammo"]).get("ok", false), "legacy ammo alias retains help")
	_check(not console._run_command("timescale", ["bad"]).get("ok", true), "handler rejects invalid numeric arguments")
	_check(not console._run_command("__unknown__", []).get("ok", true), "unknown command returns an error")
	var result := console._run_command("set_aiming", ["1"])
	_check(result.get("ok", false) and player.weapon_manager.is_aiming, "command table reaches the gameplay interface")
	console._run_command("set_aiming", ["0"])
	_check(not InputMap.has_action(&"toggle_free_cam"), "free camera is absent from the key bindings")
	if OS.is_debug_build():
		_send_key(KEY_F, true)
		_send_key(KEY_F, false)
		_check(not player.free_camera_controller.is_active(), "F does not open the free camera")
		console.open()
		await _frames(30)
		var original := player.camera_controller.get_active_camera()
		_check(console._run_command("freecam", []).get("ok", false), "freecam opens from the console")
		var free_camera := get_viewport().get_camera_3d()
		_check(player.free_camera_controller.is_active() and free_camera != original
			and free_camera.global_position.is_equal_approx(original.global_position),
			"freecam transfers the active view at the player camera position")
		console.close()
		await _frames(30)
		_check(player.has_control_lock(BasePlayer.CONTROL_LOCK_FREE_CAMERA), "closing the console leaves freecam active")
		_send_key(KEY_F, true)
		_send_key(KEY_F, false)
		_check(player.free_camera_controller.is_active(), "F does not exit the free camera")
		console.open()
		await _frames(30)
		_check(player.free_camera_controller.is_active(), "reopening the console leaves freecam active")
		_check(console._run_command("freecam", []).get("ok", false), "freecam closes from the console")
		console.close()
		await _frames(30)
		_check(not player.free_camera_controller.is_active() and player.controllable
			and get_viewport().get_camera_3d() == original, "freecam restores the player view and controls")


func _test_fire_mode_input(player: BasePlayer) -> void:
	var service = player.radial_menu_service
	var weapon := player.weapon_manager.current_weapon
	if not weapon or weapon.get_available_fire_modes().size() <= 1:
		_check(false, "test weapon exposes multiple selectable fire modes")
		return
	var initial_mode := weapon.current_fire_mode
	var press := InputEventKey.new()
	press.keycode = KEY_V
	press.physical_keycode = KEY_V
	press.pressed = true
	Input.parse_input_event(press)
	Input.flush_buffered_events()
	var release := InputEventKey.new()
	release.keycode = KEY_V
	release.physical_keycode = KEY_V
	release.pressed = false
	Input.parse_input_event(release)
	Input.flush_buffered_events()
	_check(weapon.current_fire_mode != initial_mode, "V short press cycles fire mode after deployment")

	Input.parse_input_event(press.duplicate())
	Input.flush_buffered_events()
	await get_tree().create_timer(1.1).timeout
	_check(service.is_open(), "V hold opens fire-mode radial menu after deployment")
	Input.parse_input_event(release.duplicate())
	Input.flush_buffered_events()
	_check(not service.is_open(), "releasing V closes fire-mode radial menu")


func _test_menu_input(player: BasePlayer) -> void:
	player.pause_menu.open()
	await _frames(30)
	_check(player.has_control_lock(BasePlayer.CONTROL_LOCK_PAUSE) and not player.controllable,
		"nested pause menu blocks player control")
	player.pause_menu._open_settings()
	await _frames(30)
	_check(player.settings_menu.is_open() and player.has_control_lock(BasePlayer.CONTROL_LOCK_SETTINGS),
		"pause menu still opens the migrated settings UI")
	player.settings_menu.cancel_and_close()
	await _frames(30)
	_check(player.pause_menu.is_open() and not player.has_control_lock(BasePlayer.CONTROL_LOCK_SETTINGS),
		"closing settings restores the pause menu")
	player.pause_menu.close()
	await _frames(30)
	_check(player.controllable, "closing pause releases control")
	player.console_system.open()
	await _frames(30)
	_check(not player.controllable, "nested console blocks gameplay input")
	player.console_system.close()
	await _frames(30)
	_check(player.controllable, "closing console restores control")


func _frames(count: int) -> void:
	for _frame in count:
		await get_tree().process_frame


func _check(condition: bool, message: String) -> void:
	if not condition:
		failures += 1
		push_error(message)
