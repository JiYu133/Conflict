class_name StartupOverlay
extends Control

signal exit_requested
signal skip_requested

@export var logo_texture: Texture2D

@onready var background: ColorRect = $Background
@onready var logo: TextureRect = $Logo
@onready var spinner: Control = $Spinner
@onready var warning: Label = $Warning
@onready var load_error: Label = $LoadError
@onready var exit_button: Button = $ExitButton

var _error_is_visible := false
var _logo_tween: Tween


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	mouse_filter = Control.MOUSE_FILTER_STOP
	logo.texture = logo_texture
	exit_button.pressed.connect(exit_requested.emit)


func _input(event: InputEvent) -> void:
	if _error_is_visible:
		return
	get_viewport().set_input_as_handled()
	if event is InputEventKey and event.pressed and not event.echo:
		if event.keycode == KEY_SPACE or event.physical_keycode == KEY_SPACE:
			skip_requested.emit()


func show_logo() -> void:
	logo.modulate.a = 0.0
	_logo_tween = create_tween()
	_logo_tween.tween_property(logo, "modulate:a", 1.0, 0.5)


func hide_logo(duration: float) -> void:
	_logo_tween.kill()
	await _fade_out(logo, duration)


func stop_spinner() -> void:
	spinner.hide()
	spinner.set_process(false)


func show_warning() -> void:
	warning.visible = true
	warning.modulate.a = 0.0
	var tween := create_tween()
	tween.tween_property(warning, "modulate:a", 1.0, 0.4)
	await tween.finished


func hide_warning(duration: float) -> void:
	await _fade_out(warning, duration)
	warning.visible = false


func reveal_menu(duration: float) -> void:
	await _fade_out(background, duration)


func show_load_error(error_code: int) -> void:
	_error_is_visible = true
	stop_spinner()
	logo.hide()
	push_error("Startup: title scene load failed (%s)" % error_string(error_code))
	load_error.visible = true
	exit_button.visible = true
	exit_button.grab_focus()


func _fade_out(control: Control, duration: float) -> void:
	var tween := create_tween()
	tween.tween_property(control, "modulate:a", 0.0, duration)
	await tween.finished
