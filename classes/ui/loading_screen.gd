class_name LoadingScreen
extends Control

## 可复用的场景加载展示组件。加载线程由宿主控制，本组件只负责反馈。

enum Phase { INACTIVE, LOADING, REVEALING, READY, FAILED, DEPLOYING }

@onready var briefing: Control = $LoadingContent
@onready var map_image: TextureRect = $LoadingContent/ImagePanel/MapImage
@onready var image_slot_hint: Label = map_image.get_node("ImageSlotHint")
@onready var info_column: VBoxContainer = $LoadingContent/InfoPanel/Inset/InfoColumn
@onready var briefing_scroll: ScrollContainer = info_column.get_node("BriefingScroll")
@onready var briefing_copy: VBoxContainer = briefing_scroll.get_node("Briefing")
@onready var actions: Control = info_column.get_node("Footer")
@onready var load_progress: Control = actions.get_node("LoadProgress")
@onready var status: Label = load_progress.get_node("Status")
@onready var progress: ProgressBar = load_progress.get_node("Progress")
@onready var deploy_button: Button = actions.get_node("DeployButton")
@onready var deployment_overlay: Control = $DeploymentOverlay
@onready var deployment_background: TextureRect = $DeploymentOverlay/Background
@onready var deployment_countdown: Label = $DeploymentOverlay/Countdown
@onready var deployment_fade: ColorRect = $DeploymentFade

signal deploy_requested
signal deployment_started

var _status_elapsed := 0.0
var _phase := Phase.INACTIVE
var _phase_tween: Tween

@export var default_map_image: Texture2D

func _ready() -> void:
	deploy_button.pressed.connect(_begin_deployment)
	set_process(false)

func show_loading(briefing_path: String) -> void:
	if _phase == Phase.DEPLOYING:
		return
	_reset_fade()
	_phase = Phase.LOADING
	_apply_briefing(briefing_path, null)
	_show_status("正在前往区域...", true)
	progress.value = 0.0
	set_process(true)

func show_ready(briefing_path: String, image: Texture2D) -> void:
	if _phase != Phase.LOADING:
		return
	_phase = Phase.REVEALING
	progress.value = 100.0
	set_process(false)
	_phase_tween = create_tween()
	_tween_content_alpha(0.0, 0.22)
	_phase_tween.tween_callback(_show_map_briefing.bind(briefing_path, image))
	_tween_content_alpha(1.0, 0.42)
	_phase_tween.tween_callback(_enable_deployment)

func _show_map_briefing(path: String, image: Texture2D) -> void:
	_apply_briefing(path, image if image else default_map_image)
	load_progress.hide()
	deploy_button.show()

func _enable_deployment() -> void:
	_phase = Phase.READY
	deploy_button.disabled = false
	deploy_button.grab_focus()

func _begin_deployment() -> void:
	if _phase != Phase.READY:
		return
	_phase = Phase.DEPLOYING
	deploy_button.disabled = true
	deployment_background.texture = map_image.texture
	deployment_countdown.text = "00:05:000"
	deployment_fade.color.a = 1.0
	briefing.hide()
	deployment_overlay.show()
	deployment_started.emit()
	await _fade_deployment_screen(0.0, 0.55)
	var start_usec := Time.get_ticks_usec()
	const COUNTDOWN_USEC := 5_000_000
	while true:
		var elapsed_usec := Time.get_ticks_usec() - start_usec
		var remaining_usec: int = maxi(0, COUNTDOWN_USEC - elapsed_usec)
		var total_seconds := remaining_usec / 1_000_000
		var minutes := total_seconds / 60
		var seconds := total_seconds % 60
		var milliseconds := (remaining_usec / 1000) % 1000
		deployment_countdown.text = "%02d:%02d:%03d" % [minutes, seconds, milliseconds]
		if remaining_usec <= 0:
			break
		await get_tree().process_frame
	await _fade_deployment_screen(1.0, 0.45)
	deploy_requested.emit()

func _fade_deployment_screen(target_alpha: float, duration: float) -> void:
	var tween := create_tween()
	tween.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN_OUT)
	tween.tween_property(deployment_fade, "color:a", target_alpha, duration)
	await tween.finished

func _tween_content_alpha(target_alpha: float, duration: float) -> void:
	_phase_tween.tween_property(map_image, "modulate:a", target_alpha, duration)
	_phase_tween.parallel().tween_property(briefing_scroll, "modulate:a", target_alpha, duration)
	_phase_tween.parallel().tween_property(actions, "modulate:a", target_alpha, duration)

func _reset_fade() -> void:
	if _phase_tween:
		_phase_tween.kill()
		_phase_tween = null
	map_image.modulate.a = 1.0
	briefing_scroll.modulate.a = 1.0
	actions.modulate.a = 1.0

func _apply_briefing(path: String, image: Texture2D) -> void:
	map_image.texture = image
	image_slot_hint.visible = image == null
	briefing_scroll.scroll_vertical = 0
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_warning("Unable to read battle briefing: " + path)
	for child in briefing_copy.get_children():
		var label := child as Label
		label.text = file.get_line().strip_edges() if file else ""
		label.visible = not label.text.is_empty()

func _show_status(message: String, show_progress: bool) -> void:
	deploy_button.release_focus()
	deploy_button.disabled = true
	deploy_button.hide()
	status.text = message
	_status_elapsed = 0.0
	progress.visible = show_progress
	load_progress.show()

func set_progress(value: float) -> void:
	if _phase == Phase.LOADING:
		progress.value = clampf(value, 0.0, 100.0)

func set_loading_status(message: String) -> void:
	if _phase == Phase.LOADING:
		status.text = message
		_status_elapsed = 0.0

func show_error(message: String) -> void:
	if _phase == Phase.DEPLOYING:
		return
	_reset_fade()
	_phase = Phase.FAILED
	set_process(false)
	_show_status(message, false)

func _process(delta: float) -> void:
	_status_elapsed += delta
	if _status_elapsed >= 0.45 and status.text.ends_with("..."):
		_status_elapsed = 0.0
		status.text = status.text.trim_suffix("...")
	elif _status_elapsed >= 0.45 and status.text != "" and not status.text.ends_with("..."):
		_status_elapsed = 0.0
		status.text += "."
