extends Node

var failures := 0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var map := (load("res://assets/map/TestMap.tscn") as PackedScene).instantiate()
	get_tree().root.add_child(map)
	for _frame in 20:
		await get_tree().process_frame
	var player := map.get_node("CharacterBody3D") as BasePlayer
	var manager := player.weapon_manager
	var weapon := manager.current_weapon
	_check(weapon != null, "local player equips a weapon")
	if not weapon:
		_finish()
		return

	_check(InputMap.has_action("aim"), "aim input action exists")
	_check(
		String(player.settings_service.get_value("controls/ads_input_mode", "")) in ["hold", "toggle"],
		"ADS input preference is valid"
	)
	_check(
		is_equal_approx(weapon.get_current_spread(false), weapon.get_current_spread(true)),
		"ADS cannot select a different accuracy value"
	)
	await _test_input_modes(player)
	_test_action_priority(player)
	await _test_live_transition(player, weapon)
	await _test_crouched_posture(player, weapon)
	await _test_hip_alignment(player, weapon)

	var muzzle_before := weapon.get_muzzle_direction()
	var control_before := weapon._get_control_multiplier()
	var signal_counter := {"count": 0}
	manager.aiming_changed.connect(func(_aiming: bool): signal_counter["count"] += 1)
	manager.set_aiming(true)
	manager.set_aiming(true)
	_check(manager.is_aiming and signal_counter["count"] == 1, "ADS state changes are idempotent")
	_check(
		muzzle_before.is_equal_approx(weapon.get_muzzle_direction()),
		"changing ADS state alone does not rewrite the muzzle direction"
	)
	_check(
		is_equal_approx(control_before, weapon._get_control_multiplier()),
		"ADS does not change weapon-domain recoil control"
	)

	var anchor := weapon.get_ads_anchor()
	_check(is_instance_valid(anchor), "equipped mechanical sight supplies ADSAnchor")
	var pose_root := player.camera_controller.get_weapon_pose_root()
	var pose_source := player.camera_controller.get_weapon_pose_source()
	_check(is_instance_valid(pose_root), "weapon uses an independent pose root")
	_check(is_instance_valid(pose_source) and not pose_root.is_ancestor_of(pose_source), "weapon pose does not depend on a solved hand bone")
	player.camera_controller._ads_progress = 0.25
	player.camera_controller._update_ads(0.0)
	_check(
		is_equal_approx(player.camera_controller.get_ads_blend(), 0.15625),
		"ADS uses smoothstep easing instead of a linear visual blend"
	)
	var aim_config := player.player_config.aim_config
	var base_ads_time := weapon.get_effective_ads_time()
	var raise_time := base_ads_time / aim_config.raise_speed
	var lower_time := base_ads_time / aim_config.lower_speed
	player.camera_controller._update_ads(raise_time * 0.5)
	_check(is_equal_approx(player.camera_controller.get_ads_progress(), 0.75),
		"ADS-in scales the weapon transition by the configured raise speed")
	player.camera_controller._update_ads(raise_time * 0.25)
	_check(player.camera_controller.get_ads_progress() > 0.99, "camera completes ADS transition")
	manager.set_aiming(false)
	player.camera_controller._update_ads(lower_time * 0.25)
	_check(is_equal_approx(player.camera_controller.get_ads_progress(), 0.75)
		and is_equal_approx(player.camera_controller.get_ads_blend(), 0.84375),
		"ADS-out uses the same deterministic smoothstep timing")
	var blend_before_reversal := player.camera_controller.get_ads_blend()
	manager.set_aiming(true)
	player.camera_controller._update_ads(raise_time / 16.0)
	_check(is_equal_approx(player.camera_controller.get_ads_blend(),
		lerpf(blend_before_reversal, 1.0, 0.15625)),
		"reversing mid-transition eases from the current visual pose")
	player.camera_controller._update_ads(raise_time)
	await _frames(160)
	var active_camera := player.camera_controller.get_active_camera()
	_check(anchor.global_position.distance_to(active_camera.global_position) < 0.02,
		"settled ADS anchor stays within two centimetres of the eye")
	_check((-anchor.global_basis.z).normalized().dot((-active_camera.global_basis.z).normalized()) > 0.999,
		"ADSAnchor local -Z aligns with the view forward axis")
	var min_error := INF
	var max_error := 0.0
	for _frame in 180:
		await get_tree().process_frame
		var error := anchor.global_position.distance_to(active_camera.global_position)
		min_error = minf(min_error, error)
		max_error = maxf(max_error, error)
	_check(max_error < 0.02 and max_error - min_error > 0.0001,
		"breathing is visible and bounded without right-hand feedback drift")
	player.camera_controller.refresh_weapon_pose()
	var stable_pose := pose_root.global_transform
	for _call in 60:
		player.camera_controller.refresh_weapon_pose()
	_check(pose_root.global_transform.is_equal_approx(stable_pose),
		"compatibility refresh integrates at most once per frame")
	var original_yaw := player.look_controller.get_base_yaw()
	player.look_controller.set_base_yaw(original_yaw + 0.15)
	await _frames(1)
	_check((-anchor.global_basis.z).normalized().dot((-active_camera.global_basis.z).normalized()) < 0.9999,
		"weapon retains inertia after a view change")
	await _frames(150)
	_check(anchor.global_position.distance_to(active_camera.global_position) < 0.02,
		"weapon settles after a view change")
	player.look_controller.set_base_yaw(original_yaw)
	await _frames(150)
	_test_weapon_data_invariance(player, weapon)
	_test_fallback_pose()
	_test_eye_anchor(player)
	await _test_ads_free_look(player, weapon)
	await _test_weapon_recoil(player, weapon)
	await _test_obstruction(player, weapon)
	await _test_obstruction(player, weapon, PhysicsLayers.RAGDOLL)
	await _test_pause_cancels_weapon_input(player, weapon)

	var reload_event := InputEventAction.new()
	reload_event.action = &"reload"
	reload_event.pressed = true
	player.acquire_control_lock("reload_input_test")
	player._input(reload_event)
	_check(not weapon.is_reloading, "control lock blocks reload input")
	player.release_control_lock("reload_input_test")
	player._input(reload_event)
	_check(weapon.is_reloading and not manager.is_aiming,
		"reload input starts the equipped weapon's reload and cancels ADS")
	manager.set_aiming(true)
	manager.attempt_malfunction_clearance()
	_check(not manager.is_aiming, "malfunction action cancels ADS")

	var optic_renderer := player.optic_render_controller
	_check(optic_renderer != null, "local player owns an optic renderer")
	if optic_renderer:
		_check(optic_renderer.get_optic_viewport() == null, "mechanical sights allocate no optic SubViewport")
		_check(optic_renderer.get_scope_camera() == null, "mechanical sights allocate no optic camera")
		_check(
			optic_renderer.get_bound_optic() == null,
			"mechanical sights do not spend scope render time"
		)
		await _test_synthetic_optic(player, weapon, optic_renderer)

	await _test_aim_tremor(player, weapon)
	await _test_sprint_fire_preference(player)
	var detached_parent := Node3D.new()
	detached_parent.name = "DetachedWeaponTestParent"
	get_tree().root.add_child(detached_parent)
	var detached := manager.detach_current_weapon_to(detached_parent)
	_check(detached == weapon and weapon.get_parent() == detached_parent, "weapon can detach from the independent pose rig")
	_check(manager.restore_current_weapon_to_mount(weapon), "weapon restores to the independent pose rig")
	_check(
		weapon.get_parent() == player.camera_controller.get_weapon_pose_root().get_node("WeaponSwayPivot"),
		"restored weapon returns below WeaponPoseRoot"
	)
	detached_parent.queue_free()

	map.queue_free()
	await get_tree().process_frame
	await get_tree().process_frame
	_finish()


func _test_input_modes(player: BasePlayer) -> void:
	player.settings_service.set_value("controls/ads_input_mode", "hold")
	player._input(_aim_event(true))
	_check(player.weapon_manager.is_aiming, "hold mode enters ADS on press")
	player._input(_aim_event(false))
	_check(not player.weapon_manager.is_aiming, "hold mode exits ADS on release")

	player.settings_service.set_value("controls/ads_input_mode", "toggle")
	player._input(_aim_event(true))
	_check(player.weapon_manager.is_aiming, "toggle mode enters ADS on first press")
	player._input(_aim_event(true))
	_check(not player.weapon_manager.is_aiming, "toggle mode exits ADS on second press")
	player.settings_service.set_value("controls/ads_input_mode", "hold")


func _aim_event(pressed: bool) -> InputEventAction:
	var event := InputEventAction.new()
	event.action = "aim"
	event.pressed = pressed
	return event


func _test_action_priority(player: BasePlayer) -> void:
	player.movement_controller._enter_sprint()
	_check(player.movement_controller.is_sprinting(), "test player can enter sprint")
	player._request_aim(true)
	_check(
		player.weapon_manager.is_aiming and not player.movement_controller.is_sprinting(),
		"aim input exits an active sprint"
	)
	_check(
		player.movement_controller._sprint_suppressed_until_release,
		"held sprint cannot immediately restart after aim input"
	)
	player.movement_controller._sprint_suppressed_until_release = false
	player.movement_controller._enter_sprint()
	_check(
		player.movement_controller.is_sprinting() and not player.weapon_manager.is_aiming,
		"starting a new sprint cancels ADS"
	)
	player.movement_controller._exit_sprint()


func _test_live_transition(player: BasePlayer, weapon: BaseWeapon) -> void:
	# Let the map spawn settle before measuring the render-frame motion.
	await _frames(140)
	var controller := player.camera_controller
	var camera := controller.get_active_camera()
	var tree := player.model_manager.animation_tree
	var camera_config := player.player_config.camera_config
	var anchor := weapon.get_ads_anchor()
	var hip_distance := anchor.global_position.distance_to(camera.global_position)
	var hip_eye := player.to_local(camera.global_position)
	for aiming: bool in [true, false]:
		player._input(_aim_event(aiming))
		var intermediate_frames := 0
		var camera_step := 0.0
		var rates_follow_blend := true
		for frame in 45:
			var previous_eye := camera.global_position
			await get_tree().process_frame
			camera_step = maxf(camera_step, camera.global_position.distance_to(previous_eye))
			var blend := controller.get_ads_blend()
			if blend > 0.1 and blend < 0.9:
				var sight_distance := anchor.global_position.distance_to(camera.global_position)
				if sight_distance > hip_distance * 0.1 and sight_distance < hip_distance * 0.9:
					intermediate_frames += 1
				var expected_stiffness := camera_config.spring_stiffness_h * lerpf(
					1.0, camera_config.ads_stiffness_multiplier, blend)
				rates_follow_blend = rates_follow_blend and is_equal_approx(
					controller._spring_x.stiffness, expected_stiffness) and is_equal_approx(
						float(tree.get("parameters/Idle/Rate/scale")), 1.0 - blend)
		var distance := anchor.global_position.distance_to(camera.global_position)
		var direction := "in" if aiming else "out"
		_check(intermediate_frames >= 2 and rates_follow_blend,
			"ADS-%s eases the camera spring and idle rate on live frames" % direction)
		_check(camera_step < 0.03 and (distance < 0.02 if aiming else distance > hip_distance * 0.5),
			"ADS-%s moves the sight to its endpoint without camera jumps" % direction)
		if aiming:
			var eye_travel := player.to_local(camera.global_position) - hip_eye
			_check(eye_travel.x > 0.012 and eye_travel.y < -0.01,
				"standing ADS lowers the eye and brings it toward the stock: %s" % eye_travel)


func _test_crouched_posture(player: BasePlayer, weapon: BaseWeapon) -> void:
	var camera := player.camera_controller.get_active_camera()
	player.stance_controller.set_stance(1.0)
	await _frames(100)
	var hip_eye := player.to_local(camera.global_position)
	player.weapon_manager.set_aiming(true)
	await _frames(60)
	var eye_travel := player.to_local(camera.global_position) - hip_eye
	_check(eye_travel.x > 0.012 and eye_travel.y < -0.01,
		"crouched ADS also brings the eye down toward the stock: %s" % eye_travel)
	_check(weapon.get_ads_anchor().global_position.distance_to(camera.global_position) < 0.02,
		"the crouched sight settles at the shifted eye")
	player.weapon_manager.cancel_aiming()
	player.stance_controller.set_stance(0.0)
	await _frames(100)


func _test_hip_alignment(player: BasePlayer, weapon: BaseWeapon) -> void:
	var presentation := player.weapon_presentation_controller
	var config := presentation._config
	var camera := player.camera_controller.get_active_camera()
	var weight := config.hip_alignment_weight
	var errors: Array[float] = []
	for alignment in [0.0, weight]:
		config.hip_alignment_weight = alignment
		await _frames(75)
		var sum := 0.0
		for frame in 45:
			await _frames(1)
			var view_point := camera.global_position - camera.global_basis.z * 15.0
			var to_view := (view_point - weapon.get_muzzle_position()).normalized()
			sum += rad_to_deg(weapon.get_muzzle_direction().angle_to(to_view))
		errors.append(sum / 45.0)
	_check(errors[1] > 0.1 and errors[1] < errors[0] - 0.25,
		"hip alignment brings the actual muzzle partway toward the view: %s degrees" % [errors])
	var previous_basis := player.camera_controller.get_weapon_view_transform().basis
	var previous_yaw := player.look_controller.get_base_yaw()
	player.look_controller.set_base_yaw(previous_yaw + 0.14)
	await _frames(1)
	var view := player.camera_controller.get_weapon_view_transform()
	_check(view.basis.z.angle_to(previous_basis.z) > 0.05 and weapon.get_muzzle_direction().angle_to(-view.basis.z) > 0.02,
		"a fast turn leaves visible lag rather than forcing muzzle lock")
	player.look_controller.set_base_yaw(previous_yaw)
	await _frames(75)


func _test_synthetic_optic(
	player: BasePlayer,
	weapon: BaseWeapon,
	renderer: OpticRenderController
) -> void:
	var old_optic := weapon.detach_attachment("OpticRail")
	_check(old_optic != null, "mechanical sight can be replaced for optic test")

	var config := AttachmentConfig.new()
	config.attachment_name = "ADS Test Optic"
	config.attachment_type = AttachmentConfig.AttachmentType.OPTIC
	config.allowed_slot = AttachmentSlot.SlotType.OPTIC_RAIL
	config.magnification = 1.0
	var optic := OpticAttachment.new()
	optic.name = "ADSTestOptic"
	var ads_anchor := Marker3D.new()
	ads_anchor.name = "ADSAnchor"
	optic.add_child(ads_anchor)
	var camera_anchor := Marker3D.new()
	camera_anchor.name = "OpticCameraAnchor"
	optic.add_child(camera_anchor)
	var lens := MeshInstance3D.new()
	lens.name = "LensSurface"
	lens.mesh = QuadMesh.new()
	optic.add_child(lens)
	optic.initialize(config, weapon)
	_check(
		weapon.attachment_manager.equip_to_slot(optic, "OpticRail"),
		"synthetic optic equips to the live rail"
	)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(renderer.get_bound_optic() == optic, "optic renderer binds the active optic")
	player.camera_controller._update_ads(1.0)
	renderer._process(0.0)
	_check(lens.material_override == null, "optic keeps its original lens material outside ADS")

	player.weapon_manager.set_aiming(true)
	player.camera_controller._update_ads(1.0)
	renderer._process(0.0)
	var viewport := renderer.get_optic_viewport()
	var scope_camera := renderer.get_scope_camera()
	var main_camera := player.camera_controller.get_active_camera()
	await _frames(2)
	_check(scope_camera.global_transform.is_equal_approx(camera_anchor.global_transform),
		"normal update pipeline renders the final pose after IK")
	_check(
		viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"optic viewport renders while ADS"
	)
	_check(lens.visible, "optic lens is visible while ADS")
	_check(lens.material_override is ShaderMaterial, "lens receives the viewport material while ADS")
	_check(
		is_equal_approx(scope_camera.fov, main_camera.fov),
		"1x optic camera matches the main camera FOV"
	)
	_check(
		not scope_camera.get_cull_mask_value(OpticRenderController.LOCAL_WEAPON_RENDER_LAYER),
		"optic camera excludes the local weapon render layer"
	)
	_check(viewport.world_3d == player.get_world_3d(), "optic shares the main World3D")
	_check(scope_camera.global_transform.is_equal_approx(camera_anchor.global_transform),
		"optic camera uses the final optic anchor transform")
	var material := lens.material_override as ShaderMaterial
	_check(material.get_shader_parameter("optic_texture") == viewport.get_texture(),
		"lens samples the viewport texture")
	config.magnification = 4.0
	player.settings_service.set_value("graphics/magnified_scope_mode", "pixel_zoom")
	renderer._process(0.0)
	_check(renderer.get_active_render_mode() == OpticRenderController.MODE_DUAL_CAMERA,
		"legacy pixel zoom preference cannot select a second magnification path")
	var expected_fov := rad_to_deg(2.0 * atan(tan(deg_to_rad(main_camera.fov) * 0.5) / 4.0))
	_check(is_equal_approx(scope_camera.fov, expected_fov), "4x optic uses the optical FOV formula")
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS, "4x optic renders its own camera")
	for magnification in [1.0, 4.0]:
		config.magnification = magnification
		var saved_camera := main_camera.global_transform
		main_camera.global_transform = ads_anchor.global_transform
		renderer._process(0.0)
		var aligned_visibility := renderer.get_eye_box_visibility()
		main_camera.global_position += camera_anchor.global_basis.x.normalized() * optic.eye_box_config.horizontal_tolerance
		renderer._process(0.0)
		var edge_visibility := renderer.get_eye_box_visibility()
		main_camera.global_position += camera_anchor.global_basis.x.normalized() * optic.eye_box_config.horizontal_tolerance
		renderer._process(0.0)
		_check(aligned_visibility > edge_visibility and edge_visibility > renderer.get_eye_box_visibility(),
			"eye box fades progressively at %sx" % magnification)
		main_camera.global_transform = ads_anchor.global_transform
		main_camera.global_position += camera_anchor.global_basis.z.normalized() * optic.eye_box_config.eye_relief_tolerance * 2.0
		renderer._process(0.0)
		_check(renderer.get_eye_box_visibility() < 0.1, "eye relief outside the box darkens the lens")
		main_camera.global_transform = ads_anchor.global_transform
		main_camera.rotate_object_local(Vector3.UP, deg_to_rad(optic.eye_box_config.angle_tolerance_degrees * 2.0))
		renderer._process(0.0)
		_check(renderer.get_eye_box_visibility() < 0.1, "angular eye error darkens the lens")
		main_camera.global_transform = saved_camera
	player.weapon_manager.set_aiming(false)
	player.camera_controller._update_ads(0.01)
	renderer._process(0.0)
	_check(viewport.render_target_update_mode == SubViewport.UPDATE_ALWAYS,
		"optic keeps rendering throughout ADS-out")

	player.weapon_manager.set_aiming(false)
	player.camera_controller._update_ads(1.0)
	renderer._process(0.0)
	_check(
		viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"optic viewport stops after ADS-out completes"
	)
	_check(lens.visible, "physical optic lens remains visible outside ADS")
	_check(lens.material_override == null, "optic restores its original lens material outside ADS")
	renderer._refresh_binding()
	_check(renderer.get_optic_viewport() == viewport and renderer.get_scope_camera() == scope_camera,
		"rebinding an optic reuses the existing viewport and camera")

	camera_anchor.name = "MissingCameraAnchor"
	renderer._refresh_binding()
	_check(renderer.get_bound_optic() == null and viewport.render_target_update_mode == SubViewport.UPDATE_DISABLED,
		"optic without camera anchor cannot start rendering")
	camera_anchor.name = "OpticCameraAnchor"
	lens.name = "MissingLensSurface"
	renderer._refresh_binding()
	_check(renderer.get_bound_optic() == null, "optic without lens cannot start rendering")
	lens.name = "LensSurface"
	var removed := weapon.detach_attachment("OpticRail")
	if removed:
		removed.free()
	if old_optic:
		_check(
			weapon.attachment_manager.equip_to_slot(old_optic, "OpticRail"),
			"mechanical sight is restored after the optic test"
		)
	await get_tree().process_frame
	await get_tree().process_frame


func _frames(count: int) -> void:
	for _frame in count:
		await get_tree().process_frame


func _resource_values(resource: Resource) -> Dictionary:
	var values := {}
	for property in resource.get_property_list():
		if int(property.usage) & PROPERTY_USAGE_STORAGE:
			values[property.name] = resource.get(property.name)
	return values.duplicate(true)


func _test_weapon_data_invariance(player: BasePlayer, weapon: BaseWeapon) -> void:
	var manager := player.weapon_manager
	manager.set_aiming(false)
	var configs := {weapon.config: _resource_values(weapon.config)}
	for attachment in weapon.attachment_manager.get_all_attachments():
		configs[attachment.config] = _resource_values(attachment.config)
	var stats := weapon.get_stats_snapshot()
	var recoil := weapon.recoil_component.get_physics_snapshot()
	var ammo := [weapon.ammo_component.magazines.duplicate(true), weapon.ammo_component.chambered_round]
	var camera := player.camera_controller
	camera._ads_progress = 0.0
	camera._update_recoil_camera(0.0)
	var hip_recovery := Vector2(camera._recoil_pitch_spring.stiffness, camera._recoil_yaw_spring.stiffness)
	seed(7689)
	var hip_impulse := weapon.recoil_component.physics_model.get_shot_impulse()
	var muzzle_position := weapon.get_muzzle_position()
	var muzzle_direction := weapon.get_muzzle_direction()
	manager.set_aiming(true)
	camera._ads_progress = 1.0
	camera._update_recoil_camera(0.0)
	_check(hip_recovery == Vector2(camera._recoil_pitch_spring.stiffness, camera._recoil_yaw_spring.stiffness),
		"ADS cannot accelerate even the visual recoil recovery")
	seed(7689)
	_check(hip_impulse == weapon.recoil_component.physics_model.get_shot_impulse(),
		"ADS preserves the full single-shot recoil impulse")
	_check(stats == weapon.get_stats_snapshot() and recoil == weapon.recoil_component.get_physics_snapshot(),
		"ADS leaves all weapon statistics and physical recoil parameters unchanged")
	_check(ammo == [weapon.ammo_component.magazines, weapon.ammo_component.chambered_round],
		"ADS alone leaves ammunition unchanged")
	_check(muzzle_position.is_equal_approx(weapon.get_muzzle_position()) and muzzle_direction.is_equal_approx(weapon.get_muzzle_direction()),
		"ADS toggle does not overwrite the muzzle transform")
	for resource in configs:
		_check(configs[resource] == _resource_values(resource), "ADS does not mutate weapon or attachment resources")
	var marker := weapon.find_child("Muzzle", true, false) as Node3D
	_check(marker != null, "weapon provides a physical muzzle marker")
	if marker:
		var saved := marker.transform
		marker.rotate_y(0.1)
		_check(weapon.get_muzzle_direction().is_equal_approx((-marker.global_basis.z).normalized()),
			"ballistic direction remains Muzzle local -Z while aiming")
		_check(weapon.get_muzzle_position().is_equal_approx(marker.global_position), "ballistic origin remains the physical muzzle")
		marker.transform = saved
	manager.set_aiming(false)
	player.camera_controller._update_ads(1.0)


func _test_eye_anchor(player: BasePlayer) -> void:
	var camera := player.camera_controller
	var attachment := camera._bone_attachment
	_check(attachment != null, "model supplies a head bone attachment")
	if not attachment:
		return
	var previous := camera._eye_anchor
	var marker := Marker3D.new()
	marker.name = "EyeAnchor"
	marker.position = Vector3(0.01, 0.02, -0.03)
	attachment.add_child(marker)
	camera.enable_camera()
	_check(camera.get_eye_anchor() == marker, "camera discovers EyeAnchor below the head attachment")
	_check(camera._get_head_local_position().is_equal_approx(player.to_local(marker.global_position)),
		"EyeAnchor takes priority over configured head offsets")
	camera._eye_anchor = null
	camera._bone_attachment = null
	_check(camera._get_head_local_position().is_equal_approx(Vector3(0, camera._eye_height, 0)),
		"camera without head anchor falls back to configured eye height")
	camera._bone_attachment = attachment
	camera._eye_anchor = previous
	marker.free()
	camera._sync_springs_to_head()
	for mesh in player.model_manager.model_node.find_children("*", "MeshInstance3D", true, false):
		if String(mesh.name) == "Soldier_body":
			_check(mesh.is_visible_in_tree() and mesh.layers == 1
				and mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
				"ADS preserves normal body and arm visibility")


func _test_fallback_pose() -> void:
	var parent := Node3D.new()
	add_child(parent)
	var source := Node3D.new()
	parent.add_child(source)
	var presentation := WeaponPresentationController.new()
	parent.add_child(presentation)
	var state := {"active": true, "view": Transform3D.IDENTITY, "ads_blend": 1.0, "local_velocity": Vector3.ZERO}
	presentation.initialize(func(): return state)
	var pivot := presentation.setup_weapon_rig(source, parent)
	var weapon := BaseWeapon.new()
	weapon.config = WeaponConfig.new()
	weapon.config.logic_enabled = false
	weapon.config.ads_center_offset = Vector3(0.03, -0.1, -0.2)
	# Leave the weapon outside the tree to avoid unrelated component setup.
	presentation.bind_weapon(weapon)
	for _step in 240:
		presentation._update_pose(1.0 / 60.0)
	_check(presentation.get_pose_root().global_position.distance_to(weapon.config.ads_center_offset) < 0.02,
		"weapon without ADSAnchor uses the configured fallback offset")
	var still := presentation.get_pose_root().global_position
	state["local_velocity"] = Vector3(4.0, 0.0, -4.0)
	for _step in 120:
		presentation._update_pose(1.0 / 60.0)
	var displacement := presentation.get_pose_root().global_position.distance_to(still)
	_check(displacement > 0.001 and displacement < 0.03,
		"movement retains a small bounded ADS pose offset")
	_check(pivot.get_parent() == presentation.get_pose_root(), "sway pivot remains beneath the independent pose root")
	weapon.free()
	parent.free()


func _test_pause_cancels_weapon_input(player: BasePlayer, weapon: BaseWeapon) -> void:
	weapon.trigger_held = true
	weapon._burst_remaining = 1
	player.weapon_manager.set_aiming(true)
	player.pause_menu.open()
	_check(not weapon.trigger_held and weapon._burst_remaining == 0 and not player.weapon_manager.is_aiming,
		"opening pause immediately clears held fire, queued burst and ADS")
	await _frames(30)
	player.pause_menu.close()
	await _frames(30)
	_check(player.controllable and not weapon.trigger_held and weapon._burst_remaining == 0,
		"fire stays cleared when control returns")


func _test_ads_free_look(player: BasePlayer, weapon: BaseWeapon) -> void:
	var controller := player.camera_controller
	var camera := controller.get_active_camera()
	var look := player.look_controller
	# Exercise a real eye marker that would orbit with the skull during free look.
	var added_eye: Marker3D
	if not controller.get_eye_anchor():
		added_eye = Marker3D.new()
		added_eye.name = "EyeAnchor"
		var attachment := controller._bone_attachment
		attachment.add_child(added_eye)
		added_eye.global_position = controller.get_eye_position_for_head_pose(attachment.global_transform)
		controller.bind_head_attachment()
	player.weapon_manager.set_aiming(true)
	Input.action_press("hold_breath")
	await _frames(65)
	var aim := controller.get_weapon_view_transform()
	var camera_start := camera.global_basis
	var muzzle_start := weapon.get_muzzle_transform()
	look.begin_free_look()
	# Headless display drivers cannot capture the mouse. Apply the same offsets
	# the input handler produces for a turn to the side and down.
	look._free_yaw_offset = 0.42
	look._free_pitch_offset = -0.18
	await _frames(35)
	var looked := controller.get_weapon_view_transform()
	_check(camera.global_basis.z.angle_to(camera_start.z) > 0.20, "free look turns the camera during ADS")
	_check(looked.basis.is_equal_approx(aim.basis) and looked.origin.distance_to(aim.origin) < 0.008,
		"ADS keeps its direction and eye reference during free look (view shift %.4f m)" % looked.origin.distance_to(aim.origin))
	_check(weapon.get_muzzle_direction().angle_to(-muzzle_start.basis.z) < 0.015,
		"free look does not take the gun off the aimed direction")
	look.end_free_look()
	await _frames(1)
	var returning := controller.get_weapon_view_transform()
	_check(camera.global_basis.z.angle_to(camera_start.z) > 0.02 \
		and returning.basis.is_equal_approx(aim.basis) and returning.origin.distance_to(aim.origin) < 0.008,
		"returning from free look also keeps the ADS reference unchanged")
	await _frames(30)
	_check(camera.global_basis.z.angle_to(camera_start.z) < 0.01, "the camera returns to the original direction")
	player.weapon_manager.cancel_aiming()
	Input.action_release("hold_breath")
	if added_eye:
		added_eye.free()
		controller.bind_head_attachment()
	await _frames(45)


func _test_weapon_recoil(player: BasePlayer, weapon: BaseWeapon) -> void:
	var controller := player.camera_controller
	var camera := controller.get_active_camera()
	var anchor := weapon.get_ads_anchor()
	var manager := player.weapon_manager
	manager.set_aiming(true)
	Input.action_press("hold_breath")
	await _frames(60)
	var base_yaw := _sight_yaw(camera.global_basis, anchor)
	var weapon_yaw := _sight_yaw(controller.get_weapon_view_transform().basis, anchor)
	var camera_roll := camera.global_rotation.z
	var base_aim := controller.get_weapon_view_transform().basis
	var shots := {"count": 0}
	var count_shot := func(): shots.count += 1
	weapon.fired.connect(count_shot)
	manager.set_fire_mode("semi")
	manager.press_trigger()
	manager.release_trigger()
	var sight_peak := 0.0
	var gun_peak := 0.0
	var body_peak := 0.0
	var roll_peak := 0.0
	for frame in 45:
		await _frames(1)
		sight_peak = maxf(sight_peak, absf(_sight_yaw(camera.global_basis, anchor) - base_yaw))
		var reference := controller.get_weapon_view_transform()
		gun_peak = maxf(gun_peak, absf(_sight_yaw(reference.basis, anchor) - weapon_yaw))
		body_peak = maxf(body_peak, camera.global_position.distance_to(reference.origin))
		roll_peak = maxf(roll_peak, absf(camera.global_rotation.z - camera_roll))
	_check(shots.count == 1, "the recoil test fires a single real shot")
	_check(gun_peak > deg_to_rad(0.15) and sight_peak > deg_to_rad(0.1),
		"a shot yaws the weapon and moves the sight across the view: %.2f / %.2f degrees" % [rad_to_deg(gun_peak), rad_to_deg(sight_peak)])
	_check(absf(_sight_yaw(camera.global_basis, anchor) - base_yaw) < deg_to_rad(0.15),
		"horizontal recoil settles after the single shot")
	_check(body_peak > 0.001 and body_peak < 0.009,
		"a single shot gives the camera a restrained body impulse: %.2f mm" % (body_peak * 1000.0))
	_check(camera.global_position.distance_to(controller.get_weapon_view_transform().origin) < 0.0001,
		"the body's camera displacement settles after the shot")
	_check(roll_peak > deg_to_rad(0.05) and roll_peak <= deg_to_rad(0.36),
		"a shot briefly rolls the screen within the small default limit: %.3f degrees" % rad_to_deg(roll_peak))
	_check(absf(camera.global_rotation.z - camera_roll) < deg_to_rad(0.01)
		and controller.get_weapon_view_transform().basis.is_equal_approx(base_aim), "screen roll settles without changing the base aim")

	manager.set_fire_mode("burst")
	manager.press_trigger()
	manager.release_trigger()
	var burst_peak := 0.0
	body_peak = 0.0
	roll_peak = 0.0
	for frame in 60:
		await _frames(1)
		burst_peak = maxf(burst_peak, absf(_sight_yaw(camera.global_basis, anchor) - base_yaw))
		body_peak = maxf(body_peak, camera.global_position.distance_to(controller.get_weapon_view_transform().origin))
		roll_peak = maxf(roll_peak, absf(camera.global_rotation.z - camera_roll))
	_check(shots.count == 1 + weapon.config.burst_count, "burst fire keeps its cadence with gun recoil")
	_check(burst_peak > deg_to_rad(0.1)
		and absf(_sight_yaw(camera.global_basis, anchor) - base_yaw) < deg_to_rad(0.15),
		"the sight also swings horizontally and settles after a burst")
	_check(body_peak > 0.001 and body_peak < 0.009, "body camera impulse stays bounded during a burst")
	_check(roll_peak > deg_to_rad(0.05) and roll_peak <= deg_to_rad(0.36), "screen roll stays bounded during a burst")
	weapon.fired.disconnect(count_shot)
	manager.cancel_aiming()
	Input.action_release("hold_breath")
	await _frames(60)


func _sight_yaw(view_basis: Basis, anchor: Node3D) -> float:
	var direction := view_basis.inverse() * -anchor.global_basis.z.normalized()
	return atan2(direction.x, -direction.z)


func _test_aim_tremor(player: BasePlayer, weapon: BaseWeapon) -> void:
	var tremor := player.aim_tremor_controller
	var camera := player.camera_controller
	var health := player.health_system
	Input.action_press("hold_breath")
	player.weapon_manager.set_aiming(true)
	await _frames(60)
	var ammo := weapon.ammo_component.magazines.duplicate(true)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "healthy calm ADS has no tremor")
	player.notify_near_miss(0.1)
	await _frames(15)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "a distant pass stays below the tremor threshold")
	player.notify_near_miss(1.0)
	await _frames(15)
	_check(not tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "acute pressure can trigger hand tremor at full health")
	_check(player.aim_breathing_controller.get_breath_pose().is_equal_approx(Transform3D.IDENTITY),
		"breath hold stays active while the hands tremble")
	_check(tremor.get_tremor_pose(0.0).is_equal_approx(Transform3D.IDENTITY), "tremor pose has zero weight in hip fire")
	await _frames(300)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "pressure tremor subsides after the near miss")

	health.debug_add_wound(MedicalEnums.BodyPartId.LEFT_FOREARM, 0.3, MedicalEnums.BleedRate.NONE)
	await _frames(35)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "a minor injury leaves the hands steady")
	health.debug_clear_wounds()
	health.debug_add_wound(MedicalEnums.BodyPartId.LEFT_FOREARM, 0.8, MedicalEnums.BleedRate.NONE)
	await _frames(45)
	_check(health.get_aim_tremor_factors().y > 0.25 and tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY),
		"high injury stress alone does not produce a tremor")

	health.debug_set_blood_pct(0.80)
	await _frames(35)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "moderate blood loss remains below the tremor threshold")
	health.debug_set_blood_pct(0.69)
	await _frames(35)
	_check(health.get_aim_tremor_factors().x > 0.0 and not tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY),
		"marked perfusion loss causes a small tremor")
	var pose_root := camera.get_weapon_pose_root()
	var initial_pose := pose_root.global_transform
	var max_motion := 0.0
	for frame in 20:
		await _frames(1)
		max_motion = maxf(max_motion, initial_pose.origin.distance_to(pose_root.global_position))
	_check(max_motion > 0.00003 and max_motion < 0.003,
		"medical tremor reaches the holding pose and remains bounded: %s" % max_motion)
	_check(ammo == weapon.ammo_component.magazines, "tremor does not consume ammunition")
	health.debug_set_blood_pct(1.0)
	await _frames(45)
	_check(tremor.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY), "tremor settles after the physiological factor clears")
	player.weapon_manager.cancel_aiming()
	Input.action_release("hold_breath")


func _test_sprint_fire_preference(player: BasePlayer) -> void:
	const SETTING := "controls/fire_interrupts_sprint"
	var manager := player.weapon_manager
	var movement := player.movement_controller
	var settings = player.settings_service
	var previous_setting: bool = settings.get_value(SETTING)
	var shot_count := {"value": 0}
	var count_shot := func(_weapon: BaseWeapon): shot_count.value += 1
	manager.weapon_fired.connect(count_shot)
	var fire := InputEventAction.new()
	fire.action = &"fire"
	Input.action_press("move_forward")
	Input.action_press("sprint")
	await _frames(8)
	_check(movement.is_sprinting(), "player enters sprint with forward and sprint held")

	settings.set_value(SETTING, false)
	manager.set_fire_mode("semi")
	fire.pressed = true
	player._input(fire)
	fire.pressed = false
	player._input(fire)
	_check(shot_count.value == 1 and movement.is_sprinting(), "a real shot keeps sprinting when the preference is off")
	await _frames(22)

	settings.set_value(SETTING, true)
	manager.set_fire_mode("safe")
	fire.pressed = true
	player._input(fire)
	fire.pressed = false
	player._input(fire)
	_check(shot_count.value == 1 and movement.is_sprinting(), "the safety blocks firing without interrupting sprint")
	manager.set_fire_mode("semi")
	fire.pressed = true
	player._input(fire)
	fire.pressed = false
	player._input(fire)
	_check(shot_count.value == 2 and not movement.is_sprinting(), "a real shot interrupts sprint when the preference is on")
	await _frames(6)
	_check(not movement.is_sprinting(), "the held sprint key does not immediately restart sprint")
	Input.action_release("sprint")
	await _frames(4)
	Input.action_press("sprint")
	await _frames(5)
	_check(movement.is_sprinting(), "repressing sprint restores the sprint pace")
	Input.action_release("sprint")
	Input.action_release("move_forward")
	settings.set_value(SETTING, previous_setting)
	manager.weapon_fired.disconnect(count_shot)
	await _frames(6)


func _test_obstruction(player: BasePlayer, weapon: BaseWeapon, layer: int = PhysicsLayers.WORLD) -> void:
	await _frames(160)
	var detector := player.weapon_obstruction_detector
	var presentation := player.weapon_presentation_controller
	var camera := player.camera_controller.get_active_camera()
	var clear_pose := presentation.get_pose_root().global_transform
	player._request_aim(true)
	_check(player.weapon_manager.is_aiming, "clear muzzle permits ADS")
	var wall := StaticBody3D.new()
	wall.collision_layer = layer
	wall.collision_mask = 0
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(4.0, 4.0, 0.06)
	shape.shape = box
	wall.add_child(shape)
	add_child(wall)
	wall.global_transform = Transform3D(Basis.looking_at(weapon.get_muzzle_direction()),
		camera.global_position + weapon.get_muzzle_direction() * 0.3)
	await _frames(30)
	_check(detector.get_obstruction_weight() > presentation.get_obstruction_fire_threshold(),
		"swept sphere detects geometry before the muzzle")
	_check(not player.weapon_manager.is_aiming, "muzzle obstruction cancels active ADS")
	player._request_aim(true)
	_check(not player.weapon_manager.is_aiming, "muzzle obstruction prevents entering ADS")
	_check(presentation.get_obstruction_weight() > 0.1, "obstruction weight reaches the pose controller")
	var displacement := camera.global_basis.inverse() * (presentation.get_pose_root().global_position - clear_pose.origin)
	_check(displacement.z > 0.01 and displacement.y < -0.005, "obstructed weapon retracts backward and down in view space")
	weapon.set_fire_mode("semi")
	_check(not player.weapon_manager.can_fire() and not weapon.can_fire(), "obstruction blocks both public fire interfaces")
	var ammo := [weapon.ammo_component.magazines.duplicate(true), weapon.ammo_component.chambered_round]
	var fired := {"count": 0}
	var listener := func(): fired["count"] += 1
	weapon.fired.connect(listener)
	weapon._fire_one_round()
	_check(ammo == [weapon.ammo_component.magazines, weapon.ammo_component.chambered_round] and fired["count"] == 0,
		"blocked round neither fires nor consumes ammunition")
	wall.queue_free()
	await _frames(160)
	_check(detector.get_obstruction_weight() < 0.001 and presentation.get_obstruction_weight() < 0.001,
		"weapon smoothly returns after the wall is removed")
	_check(player.weapon_manager.can_fire(), "clear weapon can fire again")
	weapon._fire_one_round()
	_check(fired["count"] == 1, "fire gate permits a real shot after obstruction clears")
	weapon.fired.disconnect(listener)
	var unavailable := WeaponObstructionDetector.new()
	unavailable.refresh()
	_check(is_zero_approx(unavailable.get_obstruction_weight()), "missing probe dependencies fail open")
	unavailable.free()
	await _frames(120)


func _check(condition: bool, message: String) -> void:
	if condition:
		return
	failures += 1
	push_error(message)


func _finish() -> void:
	print("ads_system=%s failures=%d" % ["ok" if failures == 0 else "FAILED", failures])
	get_tree().quit(0 if failures == 0 else 1)
