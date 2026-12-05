class_name TestMapEntry
extends Node3D

const DEPLOYMENT_CONTROL_LOCK := "map_deployment"

@onready var _deployment_player: BasePlayer = $CharacterBody3D
@onready var _recording: MissionRecordingOverlay = $UI/MissionRecordingOverlay

var _deployment_activation_pending := false

func hold_for_deployment() -> void:
	_deployment_player.acquire_control_lock(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.request_mouse_mode(DEPLOYMENT_CONTROL_LOCK, Input.MOUSE_MODE_VISIBLE, 200)
	process_mode = Node.PROCESS_MODE_DISABLED

func arm_deployment_activation() -> void:
	_deployment_activation_pending = true
	process_mode = Node.PROCESS_MODE_INHERIT
	show()

func _process(_delta: float) -> void:
	if not _deployment_activation_pending:
		return
	_deployment_activation_pending = false
	_deployment_player.request_mouse_mode(BasePlayer.MOUSE_OWNER_CAMERA, Input.MOUSE_MODE_CAPTURED, 0)
	_deployment_player.release_mouse_mode(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.release_control_lock(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.set_controllable(true)
	_recording.show_recording()
