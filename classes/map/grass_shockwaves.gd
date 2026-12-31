extends Node

const GrassSettings := preload("res://classes/map/grass_settings.gd")
const SLOT_UNIFORMS := [
	&"grass_explosion_0",
	&"grass_explosion_1",
	&"grass_explosion_2",
	&"grass_explosion_3",
]
const STRENGTH_UNIFORM := &"grass_explosion_strength"
const AGE_UNIFORM := &"grass_explosion_age"
const INACTIVE_AGES := Vector4(-1.0, -1.0, -1.0, -1.0)
var settings: GrassSettings = preload("res://assets/config/grass_interaction_default.tres")

var _ages := INACTIVE_AGES
var _strengths := Vector4.ZERO
var _next_slot := 0
var _last_wave_settings := Vector4.ZERO


func _ready() -> void:
	set_process(false)


## Starts a visual wave at a world-space position. Strength is normalized to 0–1.
func trigger_explosion(center: Vector3, radius: float, strength: float) -> bool:
	if not center.is_finite() or not is_finite(radius) or not is_finite(strength):
		return false
	if radius <= 0.0 or strength <= 0.0 or not is_inside_tree():
		return false

	var slot := _next_slot
	_sync_shader_settings()
	_next_slot = (_next_slot + 1) % SLOT_UNIFORMS.size()
	_strengths[slot] = minf(strength, 1.0)
	_ages[slot] = 0.0
	RenderingServer.global_shader_parameter_set(SLOT_UNIFORMS[slot], Vector4(center.x, center.y, center.z, radius))
	RenderingServer.global_shader_parameter_set(STRENGTH_UNIFORM, _strengths)
	RenderingServer.global_shader_parameter_set(AGE_UNIFORM, _ages)
	set_process(true)
	return true


func _process(delta: float) -> void:
	_sync_shader_settings()
	var lifetime := settings.explosion_travel_s + settings.explosion_recovery_s
	for slot in SLOT_UNIFORMS.size():
		if _ages[slot] >= 0.0:
			_ages[slot] += delta
			if _ages[slot] >= lifetime:
				_ages[slot] = -1.0
	RenderingServer.global_shader_parameter_set(AGE_UNIFORM, _ages)
	if _ages == INACTIVE_AGES:
		set_process(false)


func _sync_shader_settings() -> void:
	var wave := Vector4(settings.explosion_travel_s, settings.explosion_recovery_s,
		settings.explosion_side_bend, settings.explosion_height_reduction)
	if wave != _last_wave_settings:
		RenderingServer.global_shader_parameter_set(&"grass_explosion_settings", wave)
		_last_wave_settings = wave


func _exit_tree() -> void:
	if _ages != INACTIVE_AGES:
		RenderingServer.global_shader_parameter_set(AGE_UNIFORM, INACTIVE_AGES)
		_ages = INACTIVE_AGES
