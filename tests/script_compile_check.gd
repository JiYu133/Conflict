extends Node

## Loads every script under classes/ and tests/ and fails if any does not compile.
## Run: godot --headless --path . tests/script_compile_check.tscn


func _ready() -> void:
	var paths: Array[String] = []
	_collect("res://classes", paths)
	_collect("res://tests", paths)
	var bad := 0
	for p in paths:
		var s := load(p) as GDScript
		if s == null or not s.can_instantiate() and not s.is_abstract():
			bad += 1
			print("COMPILE_FAIL ", p)
	print("script_compile_check checked=%d failed=%d" % [paths.size(), bad])
	get_tree().quit(1 if bad else 0)


func _collect(dir: String, out: Array[String]) -> void:
	for f in DirAccess.get_files_at(dir):
		if f.ends_with(".gd") and not f.begins_with("script_compile_check"):
			out.append(dir + "/" + f)
	for d in DirAccess.get_directories_at(dir):
		_collect(dir + "/" + d, out)
