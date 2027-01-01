class_name EncounterController
extends Node

signal match_state_changed(state: int)
signal objective_progress_changed(progress: float, control_faction: int, objective_state: int)
signal actor_status_changed(actor: Object, status: String)
signal extraction_opened(reason: String)
signal match_finished(result: Dictionary)

@export var config: EncounterConfig
@export var objective_position: Vector3 = Vector3.ZERO
@export var extraction_position: Vector3 = Vector3(-18.0, 0.0, -16.0)

var rules: EncounterRules
var objective_zone: EncounterZone
var extraction_zone: EncounterZone
var _actors: Dictionary = {}
var _end_match_held: bool = false

func _ready() -> void:
	# Sample actor condition and ragdoll position after the medical physics step.
	process_physics_priority = 20
	set_physics_process(false)
	if not config:
		config = EncounterConfig.new()
	rules = EncounterRules.new(config)
	rules.match_state_changed.connect(func(value): match_state_changed.emit(value))
	rules.objective_progress_changed.connect(func(progress, faction, value): objective_progress_changed.emit(progress, faction, value))
	rules.actor_status_changed.connect(_on_actor_status_changed)
	rules.extraction_opened.connect(func(reason): extraction_opened.emit(reason))
	rules.match_finished.connect(_on_match_finished)
	get_window().focus_exited.connect(_on_focus_exited)
	_create_zones()

func start_match() -> void:
	set_end_match_held(false)
	rules.start_match()
	set_physics_process(true)

func register_actor(actor: Object, faction: int, is_local_player: bool = false) -> bool:
	if not is_instance_valid(actor) or not actor is Node3D:
		return false
	var actor_id := actor.get_instance_id()
	if not rules.register_actor(actor_id, faction, _is_actor_alive(actor), is_local_player, _is_actor_incapacitated(actor)):
		return false
	_actors[actor_id] = actor
	return true

func observe_medical_treatment(component: MedicalTreatmentComponent) -> void:
	if is_instance_valid(component) and is_instance_valid(component.player):
		var callback := _on_treatment_completed.bind(component.player)
		if not component.treatment_completed.is_connected(callback):
			component.treatment_completed.connect(callback)

func get_match_state() -> int:
	return rules.get_match_state()

func get_objective_state() -> Dictionary:
	return rules.get_objective_state()

func request_extraction(actor: Object = null) -> bool:
	if actor == null:
		return rules.request_extraction()
	if not is_instance_valid(actor) or not _is_actor_in_extraction(actor):
		return false
	return rules.request_extraction(actor.get_instance_id())

func get_result() -> Dictionary:
	return rules.get_result()

func get_extraction_progress() -> float:
	return rules.get_extraction_progress()

func get_local_extraction_progress() -> float:
	return rules.get_extraction_progress(rules.get_local_actor_id())

func can_end_match() -> bool:
	return rules.can_end_match()

func get_end_match_progress() -> float:
	return rules.get_end_match_progress()

## Set by the local input owner on press and release. Releasing also cancels
## accumulated time when both events land between physics ticks.
func set_end_match_held(held: bool) -> void:
	_end_match_held = held and _can_hold_end_match()
	if rules and not _end_match_held:
		rules.reset_end_match_hold()

func get_remaining_time() -> float:
	return maxf(config.match_duration - rules.elapsed_time, 0.0)

func get_actors() -> Array[Object]:
	var actors: Array[Object] = []
	for actor in _actors.values():
		if is_instance_valid(actor) and not actor.is_queued_for_deletion() \
				and rules.get_actor_status(actor.get_instance_id()) != EncounterRules.ACTOR_EXTRACTED:
			actors.append(actor)
	return actors

func _physics_process(delta: float) -> void:
	for actor_id in _actors.keys():
		var actor = _actors.get(actor_id)
		if not is_instance_valid(actor) or actor.is_queued_for_deletion():
			rules.set_actor_condition(actor_id, false, false)
			_actors.erase(actor_id)
		else:
			rules.set_actor_condition(actor_id, _is_actor_alive(actor), _is_actor_incapacitated(actor))
	if _end_match_held and not _can_hold_end_match():
		set_end_match_held(false)
	var extraction_ids: Array[int] = []
	if rules.get_match_state() == EncounterRules.MatchState.EXTRACTION_OPEN:
		extraction_ids = _extraction_actor_ids()
	rules.tick(delta, _zone_actor_ids(objective_zone), extraction_ids, _end_match_held)

func _can_hold_end_match() -> bool:
	if not rules or not rules.can_end_match() or not get_window().has_focus():
		return false
	var actor = _actors.get(rules.get_local_actor_id())
	if not is_instance_valid(actor) or actor.is_queued_for_deletion() \
			or not _is_actor_alive(actor) or not _is_actor_incapacitated(actor):
		return false
	var player := actor as BasePlayer
	return not (player and player.ui_layer and player.ui_layer.is_capturing_input())

func _zone_actor_ids(zone: EncounterZone) -> Array[int]:
	var actor_ids: Array[int] = []
	for actor in zone.get_overlapping_bodies():
		var actor_id := actor.get_instance_id()
		if _actors.has(actor_id):
			actor_ids.append(actor_id)
	return actor_ids

func _extraction_actor_ids() -> Array[int]:
	var actor_ids := _zone_actor_ids(extraction_zone)
	for actor_id in _actors:
		if rules.get_actor_status(actor_id) != EncounterRules.ACTOR_DOWN:
			continue
		# The disabled character body can still be reported for a physics tick.
		actor_ids.erase(actor_id)
		var casualty := _actors[actor_id] as BasePlayer
		if not _is_casualty_in_extraction(casualty):
			continue
		actor_ids.append(actor_id)
		var rescuer := MedicalTreatmentComponent.get_overlapping_drag_rescuer(casualty, extraction_zone)
		if is_instance_valid(rescuer):
			rules.record_casualty_assistance(actor_id, rescuer.get_instance_id())
	return actor_ids

func _is_actor_in_extraction(actor: Object) -> bool:
	if actor.is_queued_for_deletion() or not _is_actor_alive(actor):
		return false
	if _is_actor_incapacitated(actor):
		return _is_casualty_in_extraction(actor as BasePlayer)
	return actor is PhysicsBody3D and extraction_zone.overlaps_body(actor)

func _is_casualty_in_extraction(casualty: BasePlayer) -> bool:
	return is_instance_valid(casualty) and casualty.is_alive and not casualty.is_queued_for_deletion() \
		and casualty.ragdoll_system != null \
		and casualty.ragdoll_system.get_rescue_anchor() != null \
		and extraction_zone.contains_world_point(MedicalTreatmentComponent.get_casualty_world_position(casualty))

func _on_treatment_completed(casualty: BasePlayer, _treatment: int, rescuer: BasePlayer) -> void:
	if is_instance_valid(rescuer) and rescuer.can_act_physically() and not rescuer.is_queued_for_deletion() \
			and extraction_zone.overlaps_body(rescuer) and _is_casualty_in_extraction(casualty):
		rules.record_casualty_assistance(casualty.get_instance_id(), rescuer.get_instance_id())

func _is_actor_alive(actor: Object) -> bool:
	var alive = actor.get("is_alive")
	return bool(alive) if alive != null else bool(actor.get_meta("encounter_alive", true))

func _is_actor_incapacitated(actor: Object) -> bool:
	var player := actor as BasePlayer
	return not player.can_act_physically() if player else bool(actor.get_meta("encounter_incapacitated", false))

func _on_actor_status_changed(actor_id: int, status: String) -> void:
	var actor = _actors.get(actor_id)
	if is_instance_valid(actor):
		actor_status_changed.emit(actor, status)

func _on_match_finished(result: Dictionary) -> void:
	set_physics_process(false)
	set_end_match_held(false)
	match_finished.emit(result)

func _on_focus_exited() -> void:
	set_end_match_held(false)

func _create_zones() -> void:
	objective_zone = EncounterZone.new()
	objective_zone.name = "ObjectiveZone"
	objective_zone.set_radius(config.objective_radius)
	add_child(objective_zone)
	objective_zone.global_position = objective_position
	extraction_zone = EncounterZone.new()
	extraction_zone.name = "ExtractionZone"
	extraction_zone.set_radius(config.extraction_radius)
	add_child(extraction_zone)
	extraction_zone.global_position = extraction_position
