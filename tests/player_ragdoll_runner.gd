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
	var collision_shape := player.get_node("PlayerCollisionShape") as CollisionShape3D
	_api.assert_equal(collision_shape.disabled, false, "same_frame_revive_restores_collision")

	player.die()
	await ragdoll.ragdoll_physics_started
	var simulator := player.model_manager.skeleton.get_node("PhysicalBoneSimulator3D") as PhysicalBoneSimulator3D
	_api.assert_equal(simulator.is_simulating_physics(), true, "authored_simulator_started")
	_api.assert_equal(mesh.layers, 2, "first_person_mesh_uses_hidden_layer_in_physics")
	player.revive()
	_api.assert_equal(simulator.is_simulating_physics(), false, "revive_stops_simulator")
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

	var report := _api.get_assertion_report()
	print(JSON.stringify(report))
	get_tree().quit(0 if report.get("ok", false) else 1)
