class_name PlayerScreenEffects
extends Node

# ============================================================
# 玩家屏幕效果系统
# 效果层级（CanvasLayer.layer）：
#   1  UI CanvasLayer — suppression vignette behind the HUD
#   9  _physiological_canvas — 疼痛/死亡模糊与濒死视觉（单次屏幕采样）
#   9  _death_canvas  — 死亡全屏渐黑（创建顺序在生理效果之后）
#   12 _blackout_canvas — 昏迷渐黑，位于普通 HUD 上方、救援 HUD 和菜单下方
# ============================================================

# ── 疼痛效果参数 ────────────────────────────────────────────
const HIT_FEEDBACK_DECAY_TIME: float = 1.25
const HIT_ENERGY_REFERENCE_J: float = 600.0
const MAX_HIT_GLOBAL_BLUR: float = 1.25
const MAX_HIT_EDGE_BLUR: float = 8.0
const MAX_BASE_BLUR: float = 1.2
const SUPPRESSION_PER_SHOT := 0.24
const SUPPRESSION_MAX := 0.58
const SUPPRESSION_ATTACK_S := 0.15
const SUPPRESSION_HOLD_S := 0.35
const SUPPRESSION_RELEASE_S := 1.65

# ── 死亡渐黑参数 ────────────────────────────────────────────
const DEATH_FADE_TIME: float = 1.2
const DEATH_BLUR_MAX: float = 8.0

# ── 濒死视觉参数 ─────────────────────────────────────────────
const INCAPACITATION_EFFECT_SPEED := 3.0
const BLACKOUT_TIME := 0.5
const WAKE_TIME := 1.0

# ── 节点引用 ────────────────────────────────────────────────
var _blur_rect: ColorRect = null
var _vignette_rect: ColorRect = null
var _physiological_canvas: CanvasLayer = null
var _death_canvas: CanvasLayer = null   # layer=9，独立于 UI CanvasLayer
var _death_rect: ColorRect = null
var _blackout_canvas: CanvasLayer
var _blackout_rect: ColorRect

# ── 内部状态 ────────────────────────────────────────────────
var _player = null
var _settings_service = null

# 疼痛模糊
var _hit_intensity: float = 0.0
var _hit_screen_direction := Vector2.ZERO
var _blur_base: float = 0.0
var _blur_base_target: float = 0.0

var _debug_coma_preview := false
var _incapacitation_effect := 0.0
var _blackout_progress := 0.0
var _death_from_blackout := false

# 压制暗角。版本号用于丢弃上一次生命中尚未结算的弹道事件。
var _suppression_current := 0.0
var _suppression_start := 0.0
var _suppression_peak := 0.0
var _suppression_age := SUPPRESSION_HOLD_S + SUPPRESSION_RELEASE_S

# 死亡渐黑
var _death_progress: float = 0.0
var _death_active: bool = false


# ── 初始化 ──────────────────────────────────────────────────
func initialize(player, settings_service = null) -> void:
	_player = player
	_settings_service = settings_service if settings_service else (player.settings_service if player else null)
	if _settings_service and not _settings_service.value_changed.is_connected(_on_setting_changed):
		_settings_service.value_changed.connect(_on_setting_changed)


func _ready() -> void:
	_ensure_overlay_nodes.call_deferred()


func _exit_tree() -> void:
	reset_for_spawn()
	if is_instance_valid(_vignette_rect):
		_vignette_rect.queue_free()
	_vignette_rect = null


# ── 每帧更新 ────────────────────────────────────────────────
func _process(delta: float) -> void:
	if not is_instance_valid(_player):
		return
	_ensure_overlay_nodes()
	_update_suppression(delta)
	_update_medical_presentation(delta)
	_update_physiological_effect(delta)
	_update_death_fade(delta)


func _update_medical_presentation(delta: float) -> void:
	var status: BasePlayer.RescueStatus = _player.get_rescue_status()
	var unconscious := status == BasePlayer.RescueStatus.UNCONSCIOUS
	var down := status != BasePlayer.RescueStatus.NONE
	var level: float = _player.health_system.vitals.consciousness_level if down else 1.0
	var impairment := lerpf(1.0, 0.4, level) if down else 0.0
	var blacking_out := unconscious or _death_from_blackout
	_blackout_progress = move_toward(_blackout_progress, 1.0 if blacking_out else 0.0,
		delta / (BLACKOUT_TIME if blacking_out else WAKE_TIME))
	_apply_blackout()

	var effect_target := 1.0 if _debug_coma_preview else impairment
	if not _setting_enabled("graphics/coma_effect", true):
		effect_target = 0.0
	_incapacitation_effect = move_toward(_incapacitation_effect, effect_target,
		delta * INCAPACITATION_EFFECT_SPEED)
	_player.audio_controller.update_medical_audio(delta, impairment, _blackout_opacity())


func _blackout_opacity() -> float:
	return smoothstep(0.0, 1.0, _blackout_progress)


func _apply_blackout() -> void:
	if _blackout_rect:
		_blackout_rect.modulate.a = _blackout_opacity()
		_blackout_canvas.visible = _blackout_progress > 0.0 and not _death_from_blackout


func _update_physiological_effect(delta: float) -> void:
	_hit_intensity = move_toward(_hit_intensity, 0.0, delta / HIT_FEEDBACK_DECAY_TIME)
	_blur_base = lerpf(_blur_base, _blur_base_target, minf(delta * 3.0, 1.0))

	var damage_blur_scale := _setting_float("graphics/damage_blur", 1.0)
	var final_blur := (_hit_intensity * MAX_HIT_GLOBAL_BLUR + _blur_base) * damage_blur_scale
	if _death_active and _setting_enabled("graphics/death_effect", true):
		final_blur = maxf(final_blur, ease(_death_progress, -2.0) * DEATH_BLUR_MAX)

	var physiological_mat := _blur_rect.material as ShaderMaterial
	physiological_mat.set_shader_parameter("blur_amount", final_blur)
	physiological_mat.set_shader_parameter("incapacitation", _incapacitation_effect)
	physiological_mat.set_shader_parameter("hit_direction", _hit_screen_direction)
	physiological_mat.set_shader_parameter("hit_intensity", _hit_intensity * damage_blur_scale)
	physiological_mat.set_shader_parameter("hit_edge_blur", MAX_HIT_EDGE_BLUR)
	_blur_rect.visible = final_blur > 0.001 or _incapacitation_effect > 0.001 \
		or _hit_intensity * damage_blur_scale > 0.001


func _update_suppression(delta: float) -> void:
	if _suppression_peak <= 0.0:
		return
	_suppression_age += delta
	if _suppression_age < SUPPRESSION_ATTACK_S:
		_suppression_current = lerpf(_suppression_start, _suppression_peak,
			smoothstep(0.0, SUPPRESSION_ATTACK_S, _suppression_age))
	elif _suppression_age < SUPPRESSION_HOLD_S:
		_suppression_current = _suppression_peak
	else:
		var faded := smoothstep(0.0, SUPPRESSION_RELEASE_S, _suppression_age - SUPPRESSION_HOLD_S)
		_suppression_current = _suppression_peak * (1.0 - faded)
		if faded >= 1.0:
			_suppression_peak = 0.0
	_apply_suppression_vignette()


func _apply_suppression_vignette() -> void:
	if not is_instance_valid(_vignette_rect):
		return
	(_vignette_rect.material as ShaderMaterial).set_shader_parameter("strength", _suppression_current)
	_vignette_rect.visible = _suppression_current > 0.0


func _update_death_fade(delta: float) -> void:
	if not _death_rect:
		return
	var opacity := _blackout_opacity() if _death_from_blackout else 0.0
	if _death_active and _setting_enabled("graphics/death_effect", true):
		_death_progress = minf(_death_progress + delta / DEATH_FADE_TIME, 1.0)
		opacity = maxf(opacity, ease(_death_progress, -2.0))
	_death_rect.modulate.a = opacity
	_death_rect.visible = opacity > 0.0


# ── 公开 API ────────────────────────────────────────────────

## strength: normalized proximity of one missed shot, not a final opacity.
func add_suppression(strength: float) -> void:
	if _death_active or strength <= 0.0:
		return
	var carried := _suppression_peak if _suppression_age < SUPPRESSION_HOLD_S else _suppression_current
	_suppression_start = _suppression_current
	_suppression_peak = minf(carried + minf(strength, 1.0) * SUPPRESSION_PER_SHOT, SUPPRESSION_MAX)
	_suppression_age = 0.0


func reset_suppression() -> void:
	_suppression_current = 0.0
	_suppression_start = 0.0
	_suppression_peak = 0.0
	_suppression_age = SUPPRESSION_HOLD_S + SUPPRESSION_RELEASE_S
	_apply_suppression_vignette()


func on_player_died() -> void:
	_death_from_blackout = _blackout_progress > 0.0
	reset_suppression()
	trigger_death_blur()
	# Transfer the current opacity in the same frame so the death notification can draw above it.
	_update_death_fade(0.0)
	_apply_blackout()

## 死亡：渐黑 + 模糊
func trigger_death_blur() -> void:
	_ensure_overlay_nodes()
	_death_active = true
	_death_progress = 0.0


func reset_for_spawn() -> void:
	_blackout_progress = 0.0
	_death_from_blackout = false
	_death_active = false
	_death_progress = 0.0
	_incapacitation_effect = 0.0
	clear_debug_effects()
	_apply_blackout()
	if _blur_rect:
		_blur_rect.visible = false


# ── 信号回调 ────────────────────────────────────────────────

func _on_damage_taken(info: DamageInfo) -> void:
	# 受伤镜头反馈使用一次性角度冲击，而不是持续随机抖动。
	# 四肢命中通常不应像躯干/头部一样强烈地影响视线。
	var body_scale := 1.0
	match info.body_part:
		MedicalEnums.BodyPartId.HEAD:
			body_scale = 1.25
		MedicalEnums.BodyPartId.LEFT_UPPER_ARM, MedicalEnums.BodyPartId.LEFT_FOREARM, MedicalEnums.BodyPartId.RIGHT_UPPER_ARM, MedicalEnums.BodyPartId.RIGHT_FOREARM, MedicalEnums.BodyPartId.LEFT_THIGH, MedicalEnums.BodyPartId.LEFT_CALF, MedicalEnums.BodyPartId.RIGHT_THIGH, MedicalEnums.BodyPartId.RIGHT_CALF:
			body_scale = 0.65

	if _setting_float("graphics/damage_blur", 1.0) > 0.0 and info.amount > 0.0:
		var severity := clampf(info.amount / HIT_ENERGY_REFERENCE_J * body_scale, 0.0, 1.0)
		trigger_directional_hit(info.direction, severity)

	if _player and _player.is_alive and _player.controllable and _player.camera_controller:
		if _setting_float("graphics/hit_camera_impact", 1.0) > 0.0:
			_player.camera_controller.add_pain_impulse(info.direction, info.amount, body_scale)


## Trigger visual feedback without changing medical state. world_direction is
## the projectile travel direction towards the player; severity is normalized.
func trigger_directional_hit(world_direction: Vector3, severity: float) -> void:
	_ensure_overlay_nodes()
	var normalized_severity := clampf(severity, 0.0, 1.0)
	if normalized_severity <= 0.0:
		return
	_hit_intensity = maxf(_hit_intensity, normalized_severity)
	_hit_screen_direction = _world_hit_to_screen_direction(world_direction)


func set_debug_coma_effect(enabled: bool) -> void:
	_debug_coma_preview = enabled


func clear_debug_effects() -> void:
	_debug_coma_preview = false
	if not _player or _player.is_alive:
		_death_active = false
		_death_progress = 0.0
	_update_death_fade(0.0)
	reset_suppression()
	_hit_intensity = 0.0
	_hit_screen_direction = Vector2.ZERO
	_blur_base = 0.0
	_blur_base_target = 0.0


func _world_hit_to_screen_direction(world_direction: Vector3) -> Vector2:
	if world_direction.is_zero_approx() or not _player or not _player.camera_controller:
		return Vector2.ZERO
	var camera := _player.camera_controller.get_active_camera() as Camera3D
	if not is_instance_valid(camera):
		return Vector2.ZERO
	# DamageInfo stores projectile travel. Negating it points back to the source.
	var source_local := camera.global_basis.orthonormalized().inverse() \
		* -world_direction.normalized()
	# Encode horizontal azimuth on X; front/top point towards the upper edge,
	# while back/bottom point towards the lower edge.
	var screen_direction := Vector2(source_local.x, source_local.z - source_local.y)
	return screen_direction.normalized() if screen_direction.length_squared() > 0.01 \
		else Vector2.ZERO

func _on_pain_changed(level: float) -> void:
	var pain := clampf(level, 0.0, 1.0)
	_blur_base_target = maxf(0.0, (pain - 0.5) * 2.0) * (MAX_BASE_BLUR * 0.3)


func _on_setting_changed(key: String, _value: Variant) -> void:
	match key:
		"graphics/coma_effect":
			if not _setting_enabled(key, true):
				_incapacitation_effect = 0.0
		"graphics/death_effect":
			_update_death_fade(0.0)
		"graphics/damage_blur":
			if _setting_float(key, 1.0) <= 0.0:
				_hit_intensity = 0.0
				_hit_screen_direction = Vector2.ZERO
				_blur_base = 0.0
				_blur_base_target = 0.0
		"graphics/hit_camera_impact":
			if _setting_float(key, 1.0) <= 0.0 and _player and _player.camera_controller:
				_player.camera_controller.clear_pain_impulse()


func _setting_enabled(key: String, fallback: bool) -> bool:
	return bool(_settings_service.get_value(key, fallback)) if _settings_service else fallback


func _setting_float(key: String, fallback: float) -> float:
	return clampf(float(_settings_service.get_value(key, fallback)), 0.0, 1.0) if _settings_service else fallback


# ── 私有工具 ────────────────────────────────────────────────

func _find_ui_canvas() -> CanvasLayer:
	var ancestor := get_parent()
	while ancestor:
		var canvas := ancestor.get_node_or_null("UI") as CanvasLayer
		if canvas:
			return canvas
		ancestor = ancestor.get_parent()
	return null


func _ensure_overlay_nodes() -> void:
	if not is_inside_tree():
		return
	if not is_instance_valid(_blur_rect):
		_setup_overlay_nodes()
	if not is_instance_valid(_vignette_rect):
		var canvas := _find_ui_canvas()
		if canvas:
			_setup_suppression_vignette(canvas)


func _setup_suppression_vignette(canvas: CanvasLayer) -> void:
	# Draw before the HUD in the UI canvas, independent of its scene order.
	_vignette_rect = _make_fullscreen_rect(canvas, "SuppressionVignetteRect", -1,
		load("res://assets/shaders/vignette.gdshader"))
	var vignette_material := _vignette_rect.material as ShaderMaterial
	vignette_material.set_shader_parameter("inner_radius", 0.53)
	vignette_material.set_shader_parameter("outer_radius", 1.05)
	_apply_suppression_vignette()


func _setup_overlay_nodes() -> void:
	# A single layer handles every effect that reads the screen texture. The
	# death fade is created afterwards on the same layer so it remains on top.
	_physiological_canvas = CanvasLayer.new()
	_physiological_canvas.name = "PhysiologicalEffectCanvas"
	_physiological_canvas.layer = 9
	add_child(_physiological_canvas)
	_blur_rect = _make_fullscreen_rect(_physiological_canvas, "PhysiologicalEffectRect", 0,
		load("res://assets/shaders/physiological_effect.gdshader"))

	# 死亡渐黑独立 CanvasLayer(layer=9)，高于濒死效果、低于通知(10)
	_death_canvas = CanvasLayer.new()
	_death_canvas.name = "DeathFadeCanvas"
	_death_canvas.layer = 9
	add_child(_death_canvas)
	_death_rect = _make_black_rect(_death_canvas, "DeathFadeRect")

	_blackout_canvas = CanvasLayer.new()
	_blackout_canvas.name = "MedicalBlackoutCanvas"
	_blackout_canvas.layer = 12
	_blackout_canvas.visible = false
	add_child(_blackout_canvas)
	_blackout_rect = _make_black_rect(_blackout_canvas, "MedicalBlackoutRect")
	_blackout_rect.visible = true
	# A menu's screen-reading blur must sample the blacked-out frame.
	var copy := BackBufferCopy.new()
	copy.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	_blackout_canvas.add_child(copy)


func _make_black_rect(canvas: CanvasLayer, node_name: String) -> ColorRect:
	var rect := ColorRect.new()
	rect.name = node_name
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	rect.color = Color.BLACK
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.modulate.a = 0.0
	rect.visible = false
	canvas.add_child(rect)
	return rect


func _make_fullscreen_rect(canvas: CanvasLayer, node_name: String, z: int, shader: Shader) -> ColorRect:
	var rect := ColorRect.new()
	rect.name = node_name
	rect.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var mat := ShaderMaterial.new()
	mat.shader = shader
	rect.material = mat
	rect.z_index = z
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.visible = false
	canvas.add_child(rect)
	return rect
