class_name PlayerAudioController
extends Node3D

const BREATH_STREAM: AudioStream = preload("res://assets/audio/player/player_breath_a.wav")

const BREATH_VOLUME_MIN := 0.2
const BREATH_VOLUME_MAX := 0.65
const AUDIO_MAX_DISTANCE := 24.0

var _player: BasePlayer
var _breath_player: AudioStreamPlayer3D
var _breath_intensity := 0.0


func initialize(player: BasePlayer, _settings_service = null) -> void:
	_player = player
	if not is_instance_valid(_player):
		return

	_breath_player = AudioStreamPlayer3D.new()
	_breath_player.name = "BreathPlayer"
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
