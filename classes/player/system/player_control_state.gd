class_name PlayerControlState
extends Node

## 玩家控制权组件。
## 生命周期状态、临时输入接管和外部控制请求彼此独立，最终控制权由本组件统一计算。

signal control_changed(enabled: bool)

var _alive: bool = true
var _base_enabled: bool = true
var _locks: Dictionary = {}
var _mouse_requests: Dictionary = {}
var _controllable := true


func set_alive(value: bool) -> void:
	_alive = value
	_update_control()


func set_base_enabled(value: bool) -> void:
	_base_enabled = value
	_update_control()


## 新一局出生时清理上一局遗留的输入锁和鼠标请求。
## 仅由场景生命周期调用，不用于治疗或普通复活。
func reset_for_spawn() -> void:
	_alive = true
	_base_enabled = true
	_locks.clear()
	_mouse_requests.clear()
	_update_control()
	_apply_mouse_mode()


func acquire_lock(owner: String) -> void:
	if not owner.is_empty():
		_locks[owner] = true
		_update_control()


func release_lock(owner: String) -> void:
	if not owner.is_empty():
		_locks.erase(owner)
		_update_control()


func has_lock(owner: String) -> bool:
	return _locks.has(owner)


func is_controllable() -> bool:
	return _controllable


func is_controllable_ignoring(owner: String) -> bool:
	var other_locks := not _locks.is_empty() and not (_locks.size() == 1 and _locks.has(owner))
	return _alive and _base_enabled and not other_locks


func _update_control() -> void:
	var enabled := _alive and _base_enabled and _locks.is_empty()
	if enabled != _controllable:
		_controllable = enabled
		control_changed.emit(enabled)


## 鼠标模式由控制状态统一仲裁，避免暂停、自由视角和调试界面互相覆盖。
func request_mouse_mode(owner: String, mode: int, priority: int = 0) -> void:
	if owner.is_empty():
		return
	_mouse_requests[owner] = {"mode": mode, "priority": priority}
	_apply_mouse_mode()


func release_mouse_mode(owner: String) -> void:
	if owner.is_empty():
		return
	_mouse_requests.erase(owner)
	_apply_mouse_mode()


func _apply_mouse_mode() -> void:
	var selected_mode := Input.MOUSE_MODE_CAPTURED
	var selected_priority := -1
	for request in _mouse_requests.values():
		if int(request.priority) >= selected_priority:
			selected_priority = int(request.priority)
			selected_mode = int(request.mode)
	Input.set_mouse_mode(selected_mode)
