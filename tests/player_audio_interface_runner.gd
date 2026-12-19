extends Node

## Regression check for player breathing integration and disabled cough playback.
## Run: godot --headless --path . res://tests/player_audio_interface_runner.tscn
##
## 历史：原为 extends SceneTree（--script 模式）。为纳入 tools/check.ps1 的场景回归
## 并与 tests/ 其余 runner 统一，已改为场景模式。

const PLAYER_SCENE := "res://assets/map/test_map.tscn"


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var results: Dictionary = {}
	var packed := load(PLAYER_SCENE) as PackedScene
	if not packed:
		_finish({"scene_loaded": false})
		return
	results["scene_loaded"] = true

	var map := packed.instantiate()
	add_child(map)
	var player := _find_player(map)
	results["player_ready"] = player != null
	if not player:
		_finish(results)
		return

	var audio = player.get("audio_controller")
	var audio_script: Variant = audio.get_script() if audio else null
	var breath_player := audio.get_node_or_null("BreathPlayer") as AudioStreamPlayer3D if audio else null
	results["interface_ready"] = audio_script != null \
			and String(audio_script.resource_path).ends_with("player_audio_controller.gd")
	results["breath_stream_loaded"] = breath_player != null and breath_player.stream != null
	results["cough_playback_disabled"] = audio != null and not audio.has_node("CoughPlayer")
	results["stamina_audio_connected"] = player.stamina_system.breath_intensity_changed.is_connected(
		Callable(audio, "_on_breath_intensity_changed")
	)
	results["player_lifecycle_audio_connected"] = player.died.is_connected(
		Callable(audio, "_on_player_died")
	) and player.revived.is_connected(Callable(audio, "_on_player_revived"))

	map.queue_free()
	_finish(results)


func _find_player(node: Node) -> Node:
	var script: Variant = node.get_script()
	if script != null and String(script.resource_path).ends_with("base_player.gd") \
			and not bool(node.get("is_ai_player")):
		return node
	for child in node.get_children():
		var found := _find_player(child)
		if found:
			return found
	return null


func _finish(results: Dictionary) -> void:
	var passed := true
	for key in results:
		if results[key] != true:
			passed = false
	results["status"] = "passed" if passed else "failed"
	print(JSON.stringify({"status": results["status"], "results": results}))
	get_tree().quit(0 if passed else 1)
