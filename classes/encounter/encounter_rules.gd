class_name EncounterRules
extends RefCounted

signal match_state_changed(state: int)
signal objective_progress_changed(progress: float, control_faction: int, objective_state: int)
signal actor_status_changed(actor_id: int, status: String)
signal extraction_opened(reason: String)
signal match_finished(result: Dictionary)

enum MatchState { DEPLOYMENT, ACTIVE, OBJECTIVE_SECURED, EXTRACTION_OPEN, MATCH_SUCCESS, MATCH_PARTIAL_SUCCESS, MATCH_FAILED }
enum ObjectiveState { UNCONTROLLED, CONTESTED, RU_CONTROLLED, UA_CONTROLLED, SECURED }

const ACTOR_ALIVE := "alive"
const ACTOR_DOWN := "down"
const ACTOR_DEAD := "dead"
const ACTOR_EXTRACTED := "extracted"
const END_MATCH_HOLD_DURATION := 5.0

var config: EncounterConfig
var state: MatchState = MatchState.DEPLOYMENT
var objective_state: ObjectiveState = ObjectiveState.UNCONTROLLED
var elapsed_time: float = 0.0
var remaining_time: float = 0.0
var extraction_reason: String = ""

var _actors: Dictionary = {}
var _local_actor_id: int = 0
var _progress_by_faction: Dictionary = {}
var _control_faction: int = -1
var _extraction_progress: Dictionary = {}
var _end_match_progress: float = 0.0
var _result: Dictionary = {}

func _init(new_config: EncounterConfig = null) -> void:
	config = new_config if new_config else EncounterConfig.new()
	remaining_time = config.match_duration

func start_match() -> void:
	objective_state = ObjectiveState.UNCONTROLLED
	elapsed_time = 0.0
	remaining_time = config.match_duration
	extraction_reason = ""
	_progress_by_faction = {}
	_control_faction = -1
	_extraction_progress = {}
	_end_match_progress = 0.0
	_result = {}
	for record in _actors.values():
		record.assisted = false
		if record.status == ACTOR_EXTRACTED:
			record.status = ACTOR_DOWN if record.extracted_as_casualty else ACTOR_ALIVE
			record.erase("extracted_as_casualty")
	_set_state(MatchState.DEPLOYMENT)
	if config.deployment_duration <= 0.0:
		_set_state(MatchState.ACTIVE)

func register_actor(actor_id: int, faction: int, alive: bool, is_local_player: bool = false, incapacitated: bool = false) -> bool:
	if actor_id == 0 or _actors.has(actor_id):
		return false
	if is_local_player:
		if _local_actor_id != 0 or faction != config.player_faction:
			return false
		_local_actor_id = actor_id
	_actors[actor_id] = {
		"faction": faction,
		"status": _condition_status(alive, incapacitated),
		"assisted": false,
	}
	return true

func set_actor_down(actor_id: int) -> void:
	if get_actor_status(actor_id) == ACTOR_ALIVE:
		set_actor_condition(actor_id, true, true)

func set_actor_condition(actor_id: int, alive: bool, incapacitated: bool) -> void:
	var record: Dictionary = _actors.get(actor_id, {})
	var status := _condition_status(alive, incapacitated)
	if _is_finished() or record.is_empty() or record.status == ACTOR_EXTRACTED or record.status == status:
		return
	record.status = status
	record.assisted = false
	_extraction_progress.erase(actor_id)
	if actor_id == _local_actor_id:
		reset_end_match_hold()
	actor_status_changed.emit(actor_id, status)

func record_casualty_assistance(casualty_id: int, rescuer_id: int) -> bool:
	var casualty: Dictionary = _actors.get(casualty_id, {})
	var rescuer: Dictionary = _actors.get(rescuer_id, {})
	if state != MatchState.EXTRACTION_OPEN or casualty.get("status") != ACTOR_DOWN \
			or rescuer.get("status") != ACTOR_ALIVE or casualty.faction != config.player_faction \
			or rescuer.faction != casualty.faction:
		return false
	casualty.assisted = true
	return true

func get_actor_status(actor_id: int) -> String:
	var record: Dictionary = _actors.get(actor_id, {})
	return record.get("status", "")

func get_local_actor_id() -> int:
	return _local_actor_id

func can_end_match() -> bool:
	return not _is_finished() and get_actor_status(_local_actor_id) == ACTOR_DOWN

func get_end_match_progress() -> float:
	return _end_match_progress

func reset_end_match_hold() -> void:
	_end_match_progress = 0.0

func get_match_state() -> int:
	return state

func get_objective_state() -> Dictionary:
	return {
		"state": objective_state,
		"progress": get_control_progress(),
		"progress_by_faction": _progress_by_faction.duplicate(),
		"control_faction": _control_faction,
		"remaining": maxf(config.objective_control_duration - get_control_progress(), 0.0),
	}

func get_result() -> Dictionary:
	return _result.duplicate(true)

func get_extraction_progress(actor_id: int = 0) -> float:
	if actor_id != 0:
		return float(_extraction_progress.get(actor_id, 0.0))
	var progress := 0.0
	for value in _extraction_progress.values():
		progress = maxf(progress, float(value))
	return progress

func get_control_progress() -> float:
	return float(_progress_by_faction.get(_control_faction, 0.0)) if _control_faction >= 0 else 0.0

func get_alive_count(faction: int = -1) -> int:
	var count := 0
	for record in _actors.values():
		if faction >= 0 and int(record.faction) != faction:
			continue
		if record.status == ACTOR_ALIVE or record.status == ACTOR_DOWN:
			count += 1
	return count

func get_extracted_count(faction: int = -1) -> int:
	var count := 0
	for record in _actors.values():
		if faction >= 0 and int(record.faction) != faction:
			continue
		if record.status == ACTOR_EXTRACTED:
			count += 1
	return count

func tick(delta: float, objective_actor_ids: Array[int], extraction_actor_ids: Array[int], end_match_held: bool = false) -> void:
	if _is_finished():
		return
	var extraction_was_open := state == MatchState.EXTRACTION_OPEN
	if state == MatchState.DEPLOYMENT:
		elapsed_time += delta
		if elapsed_time >= config.deployment_duration:
			_set_state(MatchState.ACTIVE)
	elif state == MatchState.ACTIVE:
		elapsed_time += delta
		remaining_time = maxf(config.match_duration - elapsed_time, 0.0)
		_update_objective(delta, objective_actor_ids)
		if state == MatchState.ACTIVE and remaining_time <= 0.0:
			_open_extraction("time_expired")

	if extraction_was_open:
		_update_extraction(delta, extraction_actor_ids)
		if _completed_extraction():
			_finish(MatchState.MATCH_SUCCESS if _mission_completed() else MatchState.MATCH_PARTIAL_SUCCESS, "extraction_complete")
			return

	if _local_actor_id != 0:
		if get_actor_status(_local_actor_id) == ACTOR_DEAD:
			_finish(MatchState.MATCH_FAILED, "local_player_died")
			return
	elif state != MatchState.DEPLOYMENT and get_alive_count(config.player_faction) <= 0:
		_finish(MatchState.MATCH_FAILED, "all_friendly_actors_lost")
		return

	if end_match_held and can_end_match():
		_end_match_progress += delta
		if _end_match_progress >= END_MATCH_HOLD_DURATION or is_equal_approx(_end_match_progress, END_MATCH_HOLD_DURATION):
			_finish(MatchState.MATCH_FAILED, "local_player_ended_match")
	else:
		reset_end_match_hold()

func request_extraction(actor_id: int = 0) -> bool:
	if state != MatchState.EXTRACTION_OPEN:
		return false
	if actor_id == 0:
		return true
	# Eligibility is reported from the last area sample. Only tick can complete the hold.
	return _extraction_progress.has(actor_id)

func _update_objective(delta: float, actor_ids: Array[int]) -> void:
	var present: Dictionary = {}
	for actor_id in actor_ids:
		var record: Dictionary = _actors.get(actor_id, {})
		if record.get("status") == ACTOR_ALIVE:
			present[record.faction] = true
	var factions: Array = present.keys()
	if factions.size() > 1:
		_set_objective_state(ObjectiveState.CONTESTED)
		objective_progress_changed.emit(get_control_progress(), _control_faction, objective_state)
		return
	if factions.is_empty():
		if _control_faction >= 0 and get_alive_count(_control_faction) <= 0:
			_control_faction = -1
			_progress_by_faction.clear()
		_set_objective_state(_controlled_state())
		return
	var faction := int(factions[0])
	if _control_faction >= 0 and _control_faction != faction:
		if get_alive_count(_control_faction) <= 0:
			_progress_by_faction[_control_faction] = 0.0
		_control_faction = faction
		_progress_by_faction[faction] = 0.0
	else:
		_control_faction = faction
		_progress_by_faction[faction] = minf(
			float(_progress_by_faction.get(faction, 0.0)) + delta,
			config.objective_control_duration
		)
	_set_objective_state(ObjectiveState.RU_CONTROLLED if faction == 0 else ObjectiveState.UA_CONTROLLED)
	objective_progress_changed.emit(get_control_progress(), _control_faction, objective_state)
	if get_control_progress() >= config.objective_control_duration:
		_set_objective_state(ObjectiveState.SECURED)
		_set_state(MatchState.OBJECTIVE_SECURED)
		_open_extraction("objective_secured")

func _update_extraction(delta: float, actor_ids: Array[int]) -> void:
	var previous_progress := _extraction_progress
	_extraction_progress = {}
	for actor_id in _actors:
		var record: Dictionary = _actors[actor_id]
		if record.assisted and not actor_ids.has(actor_id):
			record.assisted = false
	for actor_id in actor_ids:
		var record: Dictionary = _actors.get(actor_id, {})
		if _extraction_progress.has(actor_id) or not _can_extract(record):
			continue
		var progress := float(previous_progress.get(actor_id, 0.0)) + delta
		if progress >= config.extraction_duration or is_equal_approx(progress, config.extraction_duration):
			_mark_extracted(actor_id, record)
		else:
			_extraction_progress[actor_id] = progress

func _open_extraction(reason: String) -> void:
	if state == MatchState.EXTRACTION_OPEN or _is_finished():
		return
	extraction_reason = reason
	_set_state(MatchState.EXTRACTION_OPEN)
	extraction_opened.emit(reason)

func _can_extract(record: Dictionary) -> bool:
	var status := String(record.get("status", ""))
	return (status == ACTOR_ALIVE or (status == ACTOR_DOWN and record.assisted)) \
		and int(record.faction) == config.player_faction

func _mark_extracted(actor_id: int, record: Dictionary) -> void:
	record.extracted_as_casualty = record.status == ACTOR_DOWN
	record.status = ACTOR_EXTRACTED
	record.assisted = false
	actor_status_changed.emit(actor_id, ACTOR_EXTRACTED)

func _completed_extraction() -> bool:
	if _local_actor_id != 0:
		return get_actor_status(_local_actor_id) == ACTOR_EXTRACTED
	return get_extracted_count(config.player_faction) > 0

func _mission_completed() -> bool:
	return objective_state == ObjectiveState.SECURED and _control_faction == config.player_faction

func _condition_status(alive: bool, incapacitated: bool) -> String:
	if not alive:
		return ACTOR_DEAD
	return ACTOR_DOWN if incapacitated else ACTOR_ALIVE

func _controlled_state() -> ObjectiveState:
	if _control_faction == 0:
		return ObjectiveState.RU_CONTROLLED
	if _control_faction == 1:
		return ObjectiveState.UA_CONTROLLED
	return ObjectiveState.UNCONTROLLED

func _set_objective_state(new_state: ObjectiveState) -> void:
	if objective_state == new_state:
		return
	objective_state = new_state
	objective_progress_changed.emit(get_control_progress(), _control_faction, objective_state)

func _set_state(new_state: MatchState) -> void:
	if state == new_state:
		return
	state = new_state
	match_state_changed.emit(state)

func _finish(final_state: MatchState, reason: String) -> void:
	if _is_finished():
		return
	var local: Dictionary = _actors.get(_local_actor_id, {})
	var local_status := String(local.get("status", ""))
	_result = {
		"state": final_state,
		"reason": reason,
		"objective_secured": objective_state == ObjectiveState.SECURED,
		"objective_faction": _control_faction,
		"mission_completed": _mission_completed(),
		"local_actor_id": _local_actor_id,
		"local_alive": local_status in [ACTOR_ALIVE, ACTOR_DOWN, ACTOR_EXTRACTED],
		"local_extracted": local_status == ACTOR_EXTRACTED,
		"local_extracted_as_casualty": bool(local.get("extracted_as_casualty", false)),
		"extracted": get_extracted_count(config.player_faction),
		"survivors": get_alive_count(config.player_faction),
		"elapsed": elapsed_time,
	}
	reset_end_match_hold()
	_set_state(final_state)
	match_finished.emit(_result.duplicate(true))

func _is_finished() -> bool:
	return state >= MatchState.MATCH_SUCCESS
