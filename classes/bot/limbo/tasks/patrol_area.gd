@tool
extends BTAction

## 在两个巡逻点之间步行，每次到点站定后再继续。
## Always RUNNING, so it works as the tree's fallback branch.

@export var center_var: StringName = &"objective_position"
@export var profile_context: StringName = &"calm"
## 最大巡逻半径（米）。默认任务区内还会留出制动余量。
@export var radius: float = 8.0
## 每个点停留的随机时长（秒）。
@export var pause_min: float = 3.0
@export var pause_max: float = 6.0
## 走不到目标点时，超过该时间就换下一个点。
@export var give_up_after: float = 12.0
## Crouch while pausing when the profile's crouch_while_holding is on.
@export var crouch_when_pausing: bool = false

const ARRIVAL_DISTANCE := 0.65
const BRAKING_MARGIN := 0.5

var _route_axis := Vector3.FORWARD
var _route_side := 1.0
var _pause := 0.0
var _travel := 0.0


func _generate_name() -> String:
	return "Patrol %.0fm around %s" % [radius, LimboUtility.decorate_var(center_var)]


func _enter() -> void:
	_pause = _pick_pause()
	_travel = 0.0
	_route_side = 1.0
	var brain := AIBT.brain_of(agent)
	if brain:
		brain.begin_action(self)
		_route_axis = -brain.bot.global_basis.z
		_route_axis.y = 0.0
		_route_axis = _route_axis.normalized()


func _tick(delta: float) -> Status:
	var brain := AIBT.brain_of(agent)
	var center_value: Variant = AIBT.get_position(blackboard, center_var)
	if not brain or center_value == null:
		return FAILURE
	var center: Vector3 = center_value
	var profile := brain.get_profile(profile_context)
	var leg_radius := radius
	if center_var == &"objective_position":
		var objective_radius: float = blackboard.get_var(&"objective_radius", radius + BRAKING_MARGIN, false)
		leg_radius = minf(leg_radius, objective_radius - BRAKING_MARGIN)
	if leg_radius <= ARRIVAL_DISTANCE:
		brain.stop()
		return RUNNING
	if _pause > 0.0:
		_pause -= delta
		brain.stop()
		if _pause <= 0.0:
			brain.set_stance(false)
		return RUNNING
	var point := center + _route_axis * leg_radius * _route_side
	_travel += delta
	var arrived := brain.move_to(point, profile, delta, false, ARRIVAL_DISTANCE)
	if arrived or _travel >= give_up_after:
		_route_side = -_route_side
		_pause = _pick_pause()
		_travel = 0.0
		brain.stop()
		brain.set_stance(crouch_when_pausing and profile.crouch_while_holding)
	return RUNNING


func _pick_pause() -> float:
	return randf_range(pause_min, maxf(pause_min, pause_max))


func _exit() -> void:
	var brain := AIBT.brain_of(agent)
	if brain:
		brain.end_action(self)
