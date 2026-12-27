@tool
extends BTAction

## 巡逻：在中心点（默认任务点）周围随机选点走过去，停留片刻再换下一个点。永远 RUNNING。
## Wanders between random points around a centre position, pausing at each.
## Always RUNNING, so it works as the tree's fallback branch.

@export var center_var: StringName = &"objective_position"
@export var profile_context: StringName = &"calm"
## 巡逻半径（米）。
@export var radius: float = 8.0
## 每个点停留的随机时长（秒）。
@export var pause_min: float = 2.0
@export var pause_max: float = 5.0
## 走不到目标点时，超过该时间就换下一个点。
@export var give_up_after: float = 12.0
## Crouch while pausing when the profile's crouch_while_holding is on.
@export var crouch_when_pausing: bool = true

var _point := Vector3.ZERO
var _has_point := false
var _pause := 0.0
var _travel := 0.0


func _generate_name() -> String:
	return "Patrol %.0fm around %s" % [radius, LimboUtility.decorate_var(center_var)]


func _enter() -> void:
	_has_point = false
	_pause = 0.0
	var brain := AIBT.brain_of(agent)
	if brain:
		brain.activity = get_task_name()
		brain.release_weapon()
		brain.set_stance(false)


func _tick(delta: float) -> Status:
	var brain := AIBT.brain_of(agent)
	var center: Variant = AIBT.get_position(blackboard, center_var)
	if not brain or center == null:
		return FAILURE
	var profile := brain.get_profile(profile_context)
	if _pause > 0.0:
		_pause -= delta
		brain.stop()
		if _pause <= 0.0:
			brain.set_stance(false)
		return RUNNING
	if not _has_point:
		var angle := randf() * TAU
		var distance := sqrt(randf()) * radius
		_point = center + Vector3(cos(angle), 0.0, sin(angle)) * distance
		_point.y = brain.bot.global_position.y
		_has_point = true
		_travel = 0.0
	_travel += delta
	var arrived := brain.move_to(_point, profile, delta)
	if arrived or _travel >= give_up_after:
		_has_point = false
		_pause = randf_range(pause_min, maxf(pause_min, pause_max))
		brain.stop()
		brain.set_stance(crouch_when_pausing and profile.crouch_while_holding)
	return RUNNING


func _exit() -> void:
	var brain := AIBT.brain_of(agent)
	if brain:
		brain.stop()
