@tool
extends BTAction

const SEARCH_RADIUS := 16.0
const APPROACH_DISTANCE := 0.85
const APPROACH_TIMEOUT := 15.0
const STUCK_TIMEOUT := 3.0
const RETRY_DELAY := 2.0
const EXTRACTION_HOLD_TIME := 0.25

var _medical: MedicalTreatmentComponent
var _casualty: BasePlayer
var _started_dragging := false
var _started_treatment := false
var _approach_time := 0.0
var _stuck_time := 0.0
var _extraction_hold_time := 0.0
var _progress_position := Vector3.ZERO
var _next_scan_time := 0.0


func _generate_name() -> String:
	return "Rescue casualty"


func _tick(delta: float) -> Status:
	var brain := AIBT.brain_of(agent)
	if not brain or brain.rescue_is_unsafe():
		return FAILURE
	if not is_instance_valid(_medical):
		var now := Time.get_ticks_msec() * 0.001
		if now < _next_scan_time:
			return FAILURE
		_next_scan_time = now + 0.4
		if not _start_rescue(brain):
			return FAILURE
	if _started_treatment:
		return RUNNING if _medical.active else SUCCESS
	if not is_instance_valid(_casualty) or not _medical.can_rescue(_casualty):
		return FAILURE
	var extraction := brain.get_open_rescue_extraction_zone()
	var position := MedicalTreatmentComponent.get_casualty_world_position(_casualty)
	if _started_dragging:
		if not extraction or _medical.get_drag_target() != _casualty:
			return FAILURE
		var rescuer := MedicalTreatmentComponent.get_overlapping_drag_rescuer(_casualty, extraction)
		if not _inside_extraction(position, extraction) or rescuer != brain.bot:
			_extraction_hold_time = 0.0
			if _is_stuck(brain.bot.global_position, delta):
				return FAILURE
			brain.move_to(extraction.global_position, brain.get_profile(&"retreat"), delta, false, 0.35)
			return RUNNING
		brain.stop()
		_extraction_hold_time += delta
		if _extraction_hold_time < EXTRACTION_HOLD_TIME:
			return RUNNING
		_medical.release_drag(false)
		_started_dragging = false
		_try_first_aid()
		return RUNNING if _started_treatment else SUCCESS

	var should_drag := extraction and not _inside_extraction(position, extraction)
	if should_drag and _medical.begin_drag(_casualty):
		_started_dragging = true
		_stuck_time = 0.0
		_progress_position = brain.bot.global_position
		return RUNNING
	if _try_first_aid():
		brain.stop()
		return RUNNING
	if not should_drag and _medical.get_available_first_aid(_casualty) < 0:
		return FAILURE
	_approach_time += delta
	if _approach_time >= APPROACH_TIMEOUT or _is_stuck(brain.bot.global_position, delta):
		return FAILURE
	var arrival := minf(APPROACH_DISTANCE, _medical.config.max_medical_distance * 0.5)
	brain.move_to(position, brain.get_profile(&"calm"), delta, false, maxf(arrival, 0.2))
	return RUNNING


func _start_rescue(brain: AIPlayerBrain) -> bool:
	var medical := brain.rescue_medical
	if not medical:
		return false
	var extraction := brain.get_open_rescue_extraction_zone()
	var nearest: BasePlayer
	var nearest_distance := SEARCH_RADIUS
	for candidate in brain.get_rescue_candidates():
		if not medical.can_rescue(candidate):
			continue
		var position := MedicalTreatmentComponent.get_casualty_world_position(candidate)
		var distance := brain.bot.global_position.distance_to(position)
		if distance >= nearest_distance:
			continue
		if medical.get_available_first_aid(candidate) < 0 and (not extraction or _inside_extraction(position, extraction)):
			continue
		nearest = candidate
		nearest_distance = distance
	if not nearest or not medical.claim_casualty(nearest):
		return false
	_medical = medical
	_casualty = nearest
	_progress_position = brain.bot.global_position
	brain.begin_action(self)
	return true


func _try_first_aid() -> bool:
	var treatment := _medical.get_available_first_aid(_casualty)
	_started_treatment = treatment >= 0 and _medical.begin_treatment_on(_casualty, treatment)
	return _started_treatment


func _inside_extraction(position: Vector3, zone: EncounterZone) -> bool:
	var radius := zone.radius - minf(zone.radius * 0.1, 0.25)
	return position.distance_squared_to(zone.global_position) <= radius * radius


func _is_stuck(position: Vector3, delta: float) -> bool:
	if (position - _progress_position).slide(Vector3.UP).length_squared() >= 0.04:
		_progress_position = position
		_stuck_time = 0.0
	_stuck_time += delta
	return _stuck_time >= STUCK_TIMEOUT


func _exit() -> void:
	if is_instance_valid(_medical):
		if _started_treatment:
			_medical.cancel_treatment(&"ai_rescue_interrupted")
		_medical.release_casualty()
		_next_scan_time = Time.get_ticks_msec() * 0.001 + RETRY_DELAY
		var brain := AIBT.brain_of(agent)
		if brain:
			brain.end_action(self)
	_medical = null
	_casualty = null
	_started_dragging = false
	_started_treatment = false
	_approach_time = 0.0
	_stuck_time = 0.0
	_extraction_hold_time = 0.0
