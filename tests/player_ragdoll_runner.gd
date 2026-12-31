extends Node3D

var _api: DebugAPI


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	_api = DebugAPI.new(get_tree())
	var config := preload("res://assets/config/player/player_config.tres").duplicate() as PlayerConfig
	config.starting_weapon = null
	config.ragdoll_config = config.ragdoll_config.duplicate() if config.ragdoll_config else RagdollConfig.new()
	config.ragdoll_config.play_death_animation = false
	var player := BasePlayer.new()
	player.player_config = config
	add_child(player)
	var ragdoll := player.ragdoll_system
	var started: Array[bool] = []
	ragdoll.ragdoll_physics_started.connect(func(): started.append(true))
	var mount := player.camera_controller.get_weapon_pose_root()
	var model := player.model_manager.model_node
	var mesh := MeshInstance3D.new()
	mesh.layers = 11
	model.add_child(mesh)
	mount.visible = false

	player.die()
	player.revive()
	await get_tree().process_frame
	_api.assert_equal(ragdoll.is_active, false, "same_frame_revive_cancels_deferred_ragdoll")
	_api.assert_equal(started.size(), 0, "cancelled_request_never_starts_physics")
	_api.assert_equal(player.collision_controller.get_collision_shape().disabled, false, "same_frame_revive_restores_collision")

	player.die()
	await ragdoll.ragdoll_physics_started
	var simulator := player.model_manager.skeleton.get_node("PhysicalBoneSimulator3D") as PhysicalBoneSimulator3D
	_api.assert_equal(simulator.is_simulating_physics(), true, "authored_simulator_started")
	var corpse_layer := 0
	var corpse_mask := 0
	for child in simulator.find_children("*", "PhysicalBone3D", true, false):
		var bone := child as PhysicalBone3D
		corpse_layer = bone.collision_layer
		corpse_mask = bone.collision_mask
		_api.assert_equal(corpse_layer, PhysicsLayers.RAGDOLL, "authored_bone_uses_ragdoll_layer_" + bone.name)
		_api.assert_equal(corpse_mask & PhysicsLayers.PLAYER_BODY, 0, "authored_bone_ignores_live_capsule_" + bone.name)
	_api.assert_equal(corpse_layer != 0, true, "found_runtime_ragdoll_bones")
	_api.assert_equal(mesh.layers, 2, "first_person_mesh_uses_hidden_layer_in_physics")
	player.revive()
	_api.assert_equal(simulator.is_simulating_physics(), false, "revive_stops_simulator")
	for child in simulator.find_children("*", "PhysicalBone3D", true, false):
		var bone := child as PhysicalBone3D
		_api.assert_equal(bone.collision_layer | bone.collision_mask, 0, "revive_removes_query_collider_" + bone.name)
	_api.assert_equal(mesh.layers, 11, "revive_restores_exact_mesh_layers")
	_api.assert_equal(mount.visible, false, "revive_preserves_a_previously_hidden_mount")

	config.ragdoll_config.play_death_animation = true
	config.ragdoll_config.death_anim_to_ragdoll_time = 0.15
	var animator := player.model_manager.animator
	if not animator.has_animation("death_front/mixamo_com"):
		var library := AnimationLibrary.new()
		var animation := Animation.new()
		animation.length = 1.0
		library.add_animation("mixamo_com", animation)
		animator.add_animation_library("death_front", library)
	player.die()
	await ragdoll.death_animation_started
	_api.assert_equal(ragdoll.current_phase, PlayerRagdollSystem.RagdollPhase.DEATH_ANIMATION, "death_animation_phase")
	player.revive()
	await get_tree().create_timer(0.25).timeout
	_api.assert_equal(started.size(), 1, "revive_during_animation_cancels_physics_transition")
	_api.assert_equal(player.model_manager.animation_tree.active, true, "animation_tree_restored")

	config.ragdoll_config.play_death_animation = false
	player.die()
	await ragdoll.ragdoll_physics_started
	player.reload_model()
	_api.assert_equal(simulator.is_simulating_physics(), false, "reload_stops_old_simulator")
	_api.assert_equal(mesh.layers, 11, "reload_restores_old_model_layers")
	await ragdoll.ragdoll_physics_started
	_api.assert_equal(ragdoll.is_active, true, "reload_binds_active_ragdoll_to_new_model")
	player.revive()
	_api.assert_equal(ragdoll.is_active, false, "revive_restores_reloaded_model")
	_api.assert_equal(player.camera_controller.get_active_camera().get_parent(), player, "revive_restores_new_model_camera")

	player.go_unconscious()
	await ragdoll.ragdoll_physics_started
	_api.assert_equal(player.animation_controller.get_current_state(), PlayerAnimationController.State.DEATH,
		"unconscious_character_suspends_locomotion")
	player.regain_consciousness()
	_api.assert_equal(ragdoll.is_active, false, "regaining_consciousness_stops_physics")
	_api.assert_equal(player.animation_controller.get_current_state(), PlayerAnimationController.State.IDLE,
		"regaining_consciousness_resumes_locomotion")
	await _test_corpse_collision(player, corpse_layer, corpse_mask)

	var report := _api.get_assertion_report()
	print(JSON.stringify(report))
	get_tree().quit(0 if report.get("ok", false) else 1)


func _test_corpse_collision(player: BasePlayer, corpse_layer: int, corpse_mask: int) -> void:
	# Use the actual model bones' masks with simple shapes for deterministic contacts.
	player.movement_controller.set_physics_process(false)
	var fixture := Node3D.new()
	add_child(fixture)
	var floor_body := StaticBody3D.new()
	floor_body.collision_layer = PhysicsLayers.WORLD
	floor_body.collision_mask = 0
	_add_box(fixture, floor_body, Vector3(40, -0.25, 0), Vector3(8, 0.5, 8))
	var lower := _make_corpse_fixture(fixture, Vector3(40, 1.0, 0), corpse_layer, corpse_mask)
	var upper := _make_corpse_fixture(fixture, Vector3(40, 3.0, 0), corpse_layer, corpse_mask)
	for frame in range(120):
		await get_tree().physics_frame
	_api.assert_equal(lower.get_colliding_bodies().has(floor_body), true, "corpse_contacts_world")
	_api.assert_equal(upper.get_colliding_bodies().has(lower), true, "corpses_make_mutual_contact")
	var crossing := Transform3D(Basis.IDENTITY, lower.global_position + Vector3(-2.0, 0.7, 0))
	_api.assert_equal(player.test_move(crossing, Vector3.RIGHT * 4.0), false, "live_capsule_crosses_corpse")

	var chest := lower.global_position
	var origin := chest + Vector3.LEFT * 0.65
	var detector := player.weapon_obstruction_detector
	detector.initialize(player, func(): return origin,
		func(): return {"position": chest + Vector3.RIGHT, "direction": Vector3.RIGHT}, func(): return 0.035)
	detector.refresh()
	_api.assert_equal(player._is_weapon_path_clear(), false, "corpse_blocks_muzzle")

	var lean := player.lean_controller
	var skeleton := player.model_manager.skeleton
	var eye_target := func(_pose: Transform3D): return chest
	var neutral: Array[Vector3] = []
	var probes: Array[int] = lean.get("_probe_bones")
	for index in probes.size():
		neutral.append(lean._get_probe_position(skeleton, eye_target, index))
	_api.assert_equal(not neutral.is_empty(), true, "lean_has_bound_clearance_probes")
	if not neutral.is_empty():
		neutral[-1] = chest + Vector3.LEFT
		var space := get_world_3d().direct_space_state
		_api.assert_equal(lean._is_clear(space, skeleton, eye_target, neutral), false, "corpse_blocks_lean_probe")
		fixture.queue_free()
		await get_tree().physics_frame
		await get_tree().physics_frame
		for index in range(neutral.size() - 1):
			neutral[index] = lean._get_probe_position(skeleton, eye_target, index)
		_api.assert_equal(lean._is_clear(space, skeleton, eye_target, neutral), true, "lean_clears_after_corpse_removed")


func _make_corpse_fixture(parent: Node3D, pos: Vector3, layer: int, mask: int) -> RigidBody3D:
	var body := RigidBody3D.new()
	body.collision_layer = layer
	body.collision_mask = mask
	body.contact_monitor = true
	body.max_contacts_reported = 8
	_add_box(parent, body, pos, Vector3.ONE)
	return body


func _add_box(parent: Node3D, body: PhysicsBody3D, pos: Vector3, size: Vector3) -> void:
	var shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	body.add_child(shape)
	body.position = pos
	parent.add_child(body)
