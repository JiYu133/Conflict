class_name WeaponReloadComponent
extends Node

## Owns the timed stages and checkpoints of one weapon's reload.
signal started
signal countdown_started(duration: float)
signal stage_started(stage: int, duration: float)
signal stage_finished(stage: int)
signal interrupted(completed_stages: Array)
signal finished

var active: bool = false
var _attempt: int = 0
var _completed_stages: Array[int] = []


func run(magazine: MagazineConfig, tactical: bool, apply_reload: Callable) -> void:
	if active or not is_inside_tree():
		return
	_attempt += 1
	var attempt := _attempt
	active = true
	started.emit()
	if not _is_current(attempt):
		return

	var stages := _get_remaining_stages(magazine, tactical)
	var duration := 0.0
	for stage in stages:
		duration += stages[stage]
	countdown_started.emit(duration)
	for stage in stages:
		if not _is_current(attempt):
			return
		var stage_duration: float = stages[stage]
		stage_started.emit(stage, stage_duration)
		if not _is_current(attempt):
			return
		await get_tree().create_timer(stage_duration).timeout
		if not _is_current(attempt):
			return
		_completed_stages.append(stage)
		stage_finished.emit(stage)

	if not _is_current(attempt):
		return
	apply_reload.call()
	if not _is_current(attempt):
		return
	active = false
	_completed_stages.clear()
	finished.emit()


func interrupt() -> void:
	if not active:
		return
	active = false
	interrupted.emit(_completed_stages.duplicate())


func _exit_tree() -> void:
	interrupt()


func _is_current(attempt: int) -> bool:
	return active and _attempt == attempt and is_inside_tree() and not get_parent().is_queued_for_deletion()


func _get_remaining_stages(magazine: MagazineConfig, tactical: bool) -> Dictionary:
	var stages := {}
	if magazine.stage_mag_out_time > 0.0:
		stages[BaseWeapon.ReloadStage.MAG_OUT] = magazine.stage_mag_out_time
	if magazine.stage_mag_in_time > 0.0:
		stages[BaseWeapon.ReloadStage.MAG_IN] = magazine.stage_mag_in_time
	if not tactical and magazine.stage_charge_time > 0.0:
		stages[BaseWeapon.ReloadStage.CHARGE] = magazine.stage_charge_time
	if stages.is_empty():
		return {BaseWeapon.ReloadStage.WHOLE: magazine.reload_time if tactical else magazine.reload_empty_time}
	for stage in _completed_stages:
		stages.erase(stage)
	return stages
