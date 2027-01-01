extends Node

var _failures := 0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	_test_rules()
	await _test_scene_zones()
	print(JSON.stringify({"status": "passed" if _failures == 0 else "failed", "failed": _failures}))
	get_tree().quit(0 if _failures == 0 else 1)


func _test_rules() -> void:
	var config := EncounterConfig.new()
	config.objective_control_duration = 2.0
	config.extraction_duration = 2.0
	var rules := EncounterRules.new(config)
	rules.register_actor(1, config.player_faction, true)
	rules.register_actor(2, 1, true)
	rules.start_match()
	rules.tick(1.0, [1, 99], [])
	_check(is_equal_approx(rules.get_control_progress(), 1.0), "only registered members count toward the objective")
	rules.tick(1.0, [1, 2], [])
	_check(rules.objective_state == EncounterRules.ObjectiveState.CONTESTED and is_equal_approx(rules.get_control_progress(), 1.0),
		"contested membership pauses progress")
	rules.set_actor_down(2)
	rules.tick(1.0, [1, 2], [])
	_check(rules.get_match_state() == EncounterRules.MatchState.EXTRACTION_OPEN, "downed actors no longer contest the objective")
	rules.tick(1.0, [], [1])
	rules.tick(1.0, [], [])
	_check(is_zero_approx(rules.get_extraction_progress()), "leaving the extraction area resets progress")
	rules.tick(2.0, [], [1])
	_check(rules.get_match_state() == EncounterRules.MatchState.MATCH_SUCCESS and rules.get_extracted_count() == 1,
		"continuous extraction membership completes the match")


func _test_scene_zones() -> void:
	var controller := EncounterController.new()
	controller.config = EncounterConfig.new()
	controller.config.objective_radius = 1.0
	controller.config.extraction_radius = 1.0
	controller.config.objective_control_duration = 0.12
	controller.config.extraction_duration = 0.12
	controller.extraction_position = Vector3(8.0, 0.0, 0.0)
	add_child(controller)
	var player := _create_actor(Vector3(1.25, 0.0, 0.0))
	var unregistered_body := _create_actor(Vector3.ZERO)
	controller.register_actor(player, controller.config.player_faction)
	controller.start_match()
	await _physics_frames(20)
	_check(controller.objective_zone.overlaps_body(player) and controller.objective_zone.overlaps_body(unregistered_body),
		"the objective area detects overlapping bodies whose origins can be outside the sphere")
	_check(controller.get_match_state() == EncounterRules.MatchState.EXTRACTION_OPEN,
		"controller sends registered overlap membership to the rules")
	_check(not controller.request_extraction(player), "manual extraction requires overlap with the extraction zone")
	player.global_position = controller.extraction_position
	await _physics_frames(20)
	_check(controller.get_match_state() == EncounterRules.MatchState.MATCH_SUCCESS,
		"moving the registered body into the extraction area completes extraction")


func _create_actor(position: Vector3) -> CharacterBody3D:
	var actor := CharacterBody3D.new()
	actor.collision_layer = PhysicsLayers.PLAYER_BODY
	actor.collision_mask = PhysicsLayers.NONE
	var collision := CollisionShape3D.new()
	var shape := SphereShape3D.new()
	shape.radius = 0.5
	collision.shape = shape
	actor.add_child(collision)
	add_child(actor)
	actor.global_position = position
	return actor


func _physics_frames(count: int) -> void:
	for _frame in count:
		await get_tree().physics_frame


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)
