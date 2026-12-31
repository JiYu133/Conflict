class_name TestMapEntry
extends Node3D

const DEPLOYMENT_CONTROL_LOCK := "map_deployment"
const GRASS_BUILD_TIMEOUT_MSEC := 30_000
const Scatter := preload("res://addons/proton_scatter/src/scatter.gd")
const GrassShockwaves := preload("res://classes/map/grass_shockwaves.gd")
const GrassInteraction := preload("res://classes/map/grass_interaction.gd")
const GrassSettings := preload("res://classes/map/grass_settings.gd")

@export var grass_settings: GrassSettings

@onready var _deployment_player: BasePlayer = $CharacterBody3D
@onready var _recording: MissionRecordingOverlay = $UI/MissionRecordingOverlay
@onready var _terrain: Node3D = $Terrain3D
@onready var _grass := get_node_or_null("ScatterGrassTrial") as Scatter
@onready var _grass_shockwaves := get_node_or_null("GrassShockwaves") as GrassShockwaves
@onready var _grass_interaction := get_node_or_null("GrassInteraction") as GrassInteraction

func _ready() -> void:
	if grass_settings:
		if _grass_interaction:
			_grass_interaction.settings = grass_settings
		if _grass_shockwaves:
			_grass_shockwaves.settings = grass_settings

func hold_for_deployment() -> void:
	_deployment_player.acquire_control_lock(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.request_mouse_mode(DEPLOYMENT_CONTROL_LOCK, Input.MOUSE_MODE_VISIBLE, 200)
	# Scatter projects grass onto terrain in physics steps while the player is held.
	_terrain.process_mode = Node.PROCESS_MODE_PAUSABLE
	if _grass:
		_grass.process_mode = Node.PROCESS_MODE_PAUSABLE
	process_mode = Node.PROCESS_MODE_DISABLED

func wait_for_grass() -> Error:
	if not _grass or not _grass.enabled or not _grass.force_rebuild_on_load:
		return OK

	var deadline := Time.get_ticks_msec() + GRASS_BUILD_TIMEOUT_MSEC
	while _grass.build_version == 0:
		if _grass.transforms and _grass.transforms.is_empty():
			return ERR_CANT_CREATE
		if Time.get_ticks_msec() >= deadline:
			return ERR_TIMEOUT
		await get_tree().process_frame

	if not is_instance_valid(_grass.output_root):
		return ERR_CANT_CREATE
	for node in _grass.output_root.find_children("*", "MultiMeshInstance3D", true, false):
		var chunk := node as MultiMeshInstance3D
		if chunk.multimesh and chunk.multimesh.mesh and chunk.multimesh.instance_count > 0:
			return OK
	return ERR_CANT_CREATE

func trigger_explosion(center: Vector3, radius: float, strength: float) -> bool:
	if not _grass_shockwaves:
		return false
	return _grass_shockwaves.trigger_explosion(center, radius, strength)

func activate_deployment() -> void:
	process_mode = Node.PROCESS_MODE_INHERIT
	_terrain.process_mode = Node.PROCESS_MODE_INHERIT
	if _grass:
		_grass.process_mode = Node.PROCESS_MODE_INHERIT
	show()
	_deployment_player.request_mouse_mode(BasePlayer.MOUSE_OWNER_CAMERA, Input.MOUSE_MODE_CAPTURED, 0)
	_deployment_player.release_mouse_mode(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.release_control_lock(DEPLOYMENT_CONTROL_LOCK)
	_deployment_player.set_controllable(true)
	_recording.show_recording()
