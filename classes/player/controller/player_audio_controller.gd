class_name PlayerAudioController
extends Node3D

const BREATH_STREAM: AudioStream = preload("res://assets/audio/player/player_breath_a.wav")

const BREATH_VOLUME_MIN := 0.2
const BREATH_VOLUME_MAX := 0.65
const AUDIO_MAX_DISTANCE := 24.0
const WORLD_BUS := &"World"
const MEDICAL_ECHO_TIME := 0.4

# AudioServer buses are shared by all players in this process.
static var _medical_bus_owner: PlayerAudioController

var _player: BasePlayer
var _breath_player: AudioStreamPlayer3D
var _breath_intensity := 0.0
var _medical_low_pass: AudioEffectLowPassFilter
var _medical_echo: AudioEffectDelay
var _medical_gain: AudioEffectAmplify
var _medical_muffle := 0.0
var _medical_echo_remaining := 0.0
var _had_impairment := false
var _medical_muted := false
var _world_was_muted := false


func initialize(player: BasePlayer, _settings_service = null) -> void:
	_player = player
	if not is_instance_valid(_player):
		return

	_breath_player = AudioStreamPlayer3D.new()
	_breath_player.name = "BreathPlayer"
	_breath_player.bus = WORLD_BUS
	_breath_player.stream = BREATH_STREAM
	_breath_player.max_distance = AUDIO_MAX_DISTANCE
	_breath_player.unit_size = 2.0
	_breath_player.position.y = _get_audio_height()
	_breath_player.finished.connect(_on_breath_finished)
	add_child(_breath_player)

	if _player.stamina_system:
		_player.stamina_system.breath_intensity_changed.connect(_on_breath_intensity_changed)
	if not _player.died.is_connected(_on_player_died):
		_player.died.connect(_on_player_died)
	if not _player.revived.is_connected(_on_player_revived):
		_player.revived.connect(_on_player_revived)


func _exit_tree() -> void:
	reset_medical_audio()


func update_medical_audio(delta: float, impairment: float, blackout: float) -> void:
	if not is_instance_valid(_player) or _player.is_ai_player:
		return
	var camera := get_viewport().get_camera_3d()
	if camera and not _player.is_ancestor_of(camera):
		reset_medical_audio()
		return
	if not camera and _medical_bus_owner != self:
		return
	# A healthy local view also releases any previous listener's effects.
	if is_instance_valid(_medical_bus_owner) and _medical_bus_owner != self:
		_medical_bus_owner.reset_medical_audio()

	_medical_muffle = move_toward(_medical_muffle, impairment, delta * 3.0)
	if _medical_muffle == 0.0 and blackout == 0.0:
		reset_medical_audio()
		return
	var bus := AudioServer.get_bus_index(WORLD_BUS)
	if bus < 0:
		return
	if _medical_bus_owner != self:
		_claim_medical_bus(bus)

	if impairment > 0.0 and not _had_impairment and blackout < 0.01:
		_medical_echo_remaining = MEDICAL_ECHO_TIME
	_had_impairment = impairment > 0.0
	_medical_echo_remaining = move_toward(_medical_echo_remaining, 0.0, delta)
	_medical_echo.tap1_active = _medical_echo_remaining > 0.0
	_medical_echo.tap1_level_db = lerpf(-60.0, -23.0, _medical_echo_remaining / MEDICAL_ECHO_TIME)
	_medical_low_pass.cutoff_hz = lerpf(20500.0, 1300.0, sqrt(_medical_muffle))
	_medical_gain.volume_db = maxf(-80.0,
		linear_to_db(maxf(1.0 - blackout, 0.0001)) - _medical_muffle * 7.0)

	if blackout >= 1.0 and not _medical_muted:
		_world_was_muted = AudioServer.is_bus_mute(bus)
		AudioServer.set_bus_mute(bus, true)
		_medical_muted = true
	elif blackout < 1.0 and _medical_muted:
		AudioServer.set_bus_mute(bus, _world_was_muted)
		_medical_muted = false


func _claim_medical_bus(bus: int) -> void:
	_medical_bus_owner = self
	_medical_low_pass = AudioEffectLowPassFilter.new()
	_medical_low_pass.cutoff_hz = 20500.0
	_medical_echo = AudioEffectDelay.new()
	_medical_echo.tap1_delay_ms = 80.0
	_medical_echo.tap1_level_db = -60.0
	_medical_echo.tap2_active = false
	_medical_echo.feedback_active = false
	_medical_gain = AudioEffectAmplify.new()
	AudioServer.add_bus_effect(bus, _medical_low_pass)
	AudioServer.add_bus_effect(bus, _medical_echo)
	AudioServer.add_bus_effect(bus, _medical_gain)


func reset_medical_audio() -> void:
	_medical_muffle = 0.0
	_medical_echo_remaining = 0.0
	_had_impairment = false
	if _medical_bus_owner != self:
		return
	var bus := AudioServer.get_bus_index(WORLD_BUS)
	if bus >= 0:
		# Match effect resources by identity so other bus effects keep their slots.
		for slot in range(AudioServer.get_bus_effect_count(bus) - 1, -1, -1):
			var effect := AudioServer.get_bus_effect(bus, slot)
			if effect == _medical_low_pass or effect == _medical_echo or effect == _medical_gain:
				AudioServer.remove_bus_effect(bus, slot)
		if _medical_muted:
			AudioServer.set_bus_mute(bus, _world_was_muted)
	_medical_muted = false
	_medical_low_pass = null
	_medical_echo = null
	_medical_gain = null
	_medical_bus_owner = null


func _get_audio_height() -> float:
	return _player.player_config.camera_stand_eye_height if _player.player_config else 1.6


func _on_breath_intensity_changed(intensity: float) -> void:
	_breath_intensity = clampf(intensity, 0.0, 1.0)
	if _breath_intensity <= 0.0:
		_breath_player.stop()
		return
	if not _breath_player.playing:
		_play_breath()


func _play_breath() -> void:
	if not _breath_player or _breath_intensity <= 0.0:
		return
	var strength := lerpf(BREATH_VOLUME_MIN, BREATH_VOLUME_MAX, _breath_intensity)
	_breath_player.volume_db = linear_to_db(strength)
	_breath_player.pitch_scale = randf_range(0.96, 1.04) \
		* lerpf(0.92, 1.08, _breath_intensity)
	_breath_player.play()


func _on_breath_finished() -> void:
	if _breath_intensity > 0.0 and _player and _player.is_alive:
		_play_breath()


func _on_player_died() -> void:
	_breath_intensity = 0.0
	_breath_player.stop()


func _on_player_revived() -> void:
	_breath_intensity = 0.0
	_breath_player.stop()
