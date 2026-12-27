extends Control

const TITLE_SCENE_PATH := "res://assets/title/title_screen.tscn"
const MINIMUM_LOGO_TIME := 0.65
const WARNING_TIME := 3.0
const BLACK_HOLD_TIME := 0.12
const SKIP_FADE_TIME := 0.2

@onready var overlay: StartupOverlay = $OverlayLayer/StartupOverlay

var _skip_requested := false


func _ready() -> void:
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	overlay.exit_requested.connect(_exit_game)
	overlay.skip_requested.connect(func() -> void: _skip_requested = true)
	overlay.show_logo()
	await get_tree().process_frame
	var title_screen := await _load_title_screen()
	if title_screen == null:
		return
	await overlay.hide_logo(SKIP_FADE_TIME if _skip_requested else 0.35)
	await get_tree().create_timer(BLACK_HOLD_TIME).timeout
	if not _skip_requested:
		await overlay.show_warning()
		await _wait_or_skip(WARNING_TIME)
		await overlay.hide_warning(SKIP_FADE_TIME if _skip_requested else 0.35)
		await get_tree().create_timer(BLACK_HOLD_TIME).timeout
	await overlay.reveal_menu(0.3 if _skip_requested else 0.65)
	_enter_title_screen(title_screen)


func _load_title_screen() -> Node3D:
	var logo_start_time := Time.get_ticks_msec()
	var request_error := ResourceLoader.load_threaded_request(TITLE_SCENE_PATH, "PackedScene")
	if request_error != OK:
		overlay.show_load_error(request_error)
		return null

	while true:
		var load_status := ResourceLoader.load_threaded_get_status(TITLE_SCENE_PATH)
		if load_status == ResourceLoader.THREAD_LOAD_LOADED:
			var packed_scene := ResourceLoader.load_threaded_get(TITLE_SCENE_PATH) as PackedScene
			if not packed_scene:
				overlay.show_load_error(ERR_CANT_OPEN)
				return null
			var title_screen := packed_scene.instantiate()
			if not (title_screen is Node3D and title_screen.has_method("activate_initial_menu")):
				if title_screen != null:
					title_screen.free()
				overlay.show_load_error(ERR_INVALID_DATA)
				return null
			title_screen.set("defer_activation", true)
			get_tree().root.add_child(title_screen)
			overlay.stop_spinner()
			var logo_elapsed := float(Time.get_ticks_msec() - logo_start_time) / 1000.0
			if logo_elapsed < MINIMUM_LOGO_TIME:
				await _wait_or_skip(MINIMUM_LOGO_TIME - logo_elapsed)
			return title_screen as Node3D
		if load_status in [ResourceLoader.THREAD_LOAD_FAILED, ResourceLoader.THREAD_LOAD_INVALID_RESOURCE]:
			overlay.show_load_error(ERR_CANT_OPEN)
			return null
		await get_tree().process_frame
	return null


func _wait_or_skip(duration: float) -> void:
	var timer := get_tree().create_timer(duration)
	while not _skip_requested and timer.time_left > 0.0:
		await get_tree().process_frame


func _enter_title_screen(title_screen: Node3D) -> void:
	get_tree().current_scene = title_screen
	title_screen.call("activate_initial_menu")
	queue_free()


func _exit_game() -> void:
	get_tree().quit()
