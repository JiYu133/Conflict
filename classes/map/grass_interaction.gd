extends Node

const BodyContact := preload("res://classes/player/system/player_grass_contact.gd")
const GrassSettings := preload("res://classes/map/grass_settings.gd")
const MAX_CAPSULES := 8
const MAX_SHOTS := 4
const CONTACT_VIEW_DISTANCE_SQUARED := 52.0 * 52.0
const TEXTURE_WIDTH := MAX_CAPSULES * 2 + MAX_SHOTS

var settings: GrassSettings = preload("res://assets/config/grass_interaction_default.tres")

@onready var _map := get_parent() as Node3D

var _wind_offset := Vector2.ZERO
var _last_wind := Vector4.ZERO
var _last_motion_settings := Vector4.ZERO
var _last_shot_settings := Vector3.ZERO
var _capsules := PackedVector4Array()
var _shots := PackedVector4Array()
var _next_shot := 0
var _used_shots := 0
var _data := PackedFloat32Array()
var _uploaded_data := PackedFloat32Array()
var _image: Image
var _texture: ImageTexture
var _counts := Vector2i.ZERO
var _last_bounds := Vector4.ZERO


func _ready() -> void:
	add_to_group(&"muzzle_blast_receivers")
	_shots.resize(MAX_SHOTS)
	for slot in MAX_SHOTS:
		_shots[slot].w = -1.0
	_data.resize(TEXTURE_WIDTH * 4)


func on_muzzle_blast(origin: Vector3, direction: Vector3, world: World3D) -> void:
	if settings.muzzle_strength <= 0.0 or not _map.is_visible_in_tree() or world != _map.get_world_3d():
		return
	var camera := _map.get_viewport().get_camera_3d()
	if not camera or origin.distance_squared_to(camera.global_position) > CONTACT_VIEW_DISTANCE_SQUARED:
		return
	var center := origin + direction * 0.4
	_shots[_next_shot] = Vector4(center.x, center.y, center.z, 0.0)
	_next_shot = (_next_shot + 1) % MAX_SHOTS
	_used_shots = mini(_used_shots + 1, MAX_SHOTS)


func _process(delta: float) -> void:
	if not _map.is_visible_in_tree():
		_clear_shader_state()
		return
	_sync_shader_settings()
	_update_wind(delta)
	_capsules.clear()
	var camera := _map.get_viewport().get_camera_3d()
	if camera and (settings.player_pressure > 0.0 or settings.corpse_pressure > 0.0):
		_collect_capsules(camera.global_position)
	_upload_contacts(delta)


func _sync_shader_settings() -> void:
	var motion := Vector4(settings.wind_bend_per_mps, settings.wind_noise_scale_m,
		settings.body_side_bend, settings.body_height_reduction)
	if motion != _last_motion_settings:
		RenderingServer.global_shader_parameter_set(&"grass_motion_settings", motion)
		_last_motion_settings = motion

	var shot := Vector3(settings.muzzle_radius_m, settings.muzzle_duration_s, settings.muzzle_strength)
	if shot != _last_shot_settings:
		RenderingServer.global_shader_parameter_set(&"grass_muzzle_settings", shot)
		_last_shot_settings = shot


func _update_wind(delta: float) -> void:
	var horizontal := settings.wind_direction.normalized() * maxf(settings.wind_speed_mps, 0.0)
	_wind_offset -= horizontal * (settings.wind_pattern_speed * delta)
	_wind_offset = _wind_offset.posmod(1.0)
	var wind := Vector4(horizontal.x, horizontal.y, _wind_offset.x, _wind_offset.y)
	if wind != _last_wind:
		RenderingServer.global_shader_parameter_set(&"grass_wind", wind)
		_last_wind = wind


func _collect_capsules(camera_position: Vector3) -> void:
	var nearby: Array[BodyContact] = []
	var world := _map.get_world_3d()
	for node in get_tree().get_nodes_in_group(BodyContact.GROUP):
		var contact := node as BodyContact
		if not contact.player.is_node_ready() or contact.player.get_world_3d() != world:
			continue
		if contact.player.global_position.distance_squared_to(camera_position) <= CONTACT_VIEW_DISTANCE_SQUARED:
			nearby.append(contact)
	# Reserve the small shader budget for the bodies nearest the viewer.
	nearby.sort_custom(func(a: BodyContact, b: BodyContact) -> bool:
		var distance_a := a.player.global_position.distance_squared_to(camera_position)
		var distance_b := b.player.global_position.distance_squared_to(camera_position)
		return distance_a < distance_b
	)
	for contact in nearby:
		contact.append_capsules(_capsules, MAX_CAPSULES, settings)
		if _capsules.size() >= MAX_CAPSULES * 2:
			break


func _upload_contacts(delta: float) -> void:
	var bounds_min := Vector2(INF, INF)
	var bounds_max := Vector2(-INF, -INF)
	for index in range(0, _capsules.size(), 2):
		var a := _capsules[index]
		var b := _capsules[index + 1]
		var start := Vector2(a.x, a.z)
		var end := Vector2(b.x, b.z)
		var reach := Vector2.ONE * a.w
		bounds_min = bounds_min.min(start.min(end) - reach)
		bounds_max = bounds_max.max(start.max(end) + reach)
		_write(index, a)
		_write(index + 1, b)

	var shot_count := 0
	for slot in _used_shots:
		var shot := _shots[slot]
		if shot.w < 0.0:
			continue
		if shot.w >= settings.muzzle_duration_s or settings.muzzle_strength <= 0.0:
			_shots[slot].w = -1.0
			continue
		var center := Vector2(shot.x, shot.z)
		var reach := Vector2.ONE * settings.muzzle_radius_m
		bounds_min = bounds_min.min(center - reach)
		bounds_max = bounds_max.max(center + reach)
		_write(MAX_CAPSULES * 2 + shot_count, shot)
		shot_count += 1
		_shots[slot].w += delta

	@warning_ignore("integer_division")
	var counts := Vector2i(_capsules.size() / 2, shot_count)
	if counts != Vector2i.ZERO and _data != _uploaded_data:
		var bytes := _data.to_byte_array()
		if not _texture:
			_image = Image.create_from_data(TEXTURE_WIDTH, 1, false, Image.FORMAT_RGBAF, bytes)
			_texture = ImageTexture.create_from_image(_image)
			RenderingServer.global_shader_parameter_set(&"grass_contact_data", _texture)
		else:
			_image.set_data(TEXTURE_WIDTH, 1, false, Image.FORMAT_RGBAF, bytes)
			_texture.update(_image)
		_uploaded_data = _data.duplicate()
	if counts != Vector2i.ZERO:
		var bounds := Vector4(bounds_min.x, bounds_min.y, bounds_max.x, bounds_max.y)
		if bounds != _last_bounds:
			RenderingServer.global_shader_parameter_set(&"grass_contact_bounds", bounds)
			_last_bounds = bounds
	if counts != _counts:
		RenderingServer.global_shader_parameter_set(&"grass_contact_counts", counts)
		_counts = counts


func _write(index: int, value: Vector4) -> void:
	var offset := index * 4
	_data[offset] = value.x
	_data[offset + 1] = value.y
	_data[offset + 2] = value.z
	_data[offset + 3] = value.w


func _clear_shader_state() -> void:
	if _counts != Vector2i.ZERO:
		RenderingServer.global_shader_parameter_set(&"grass_contact_counts", Vector2i.ZERO)
		_counts = Vector2i.ZERO
	if _last_wind != Vector4.ZERO:
		RenderingServer.global_shader_parameter_set(&"grass_wind", Vector4.ZERO)
		_last_wind = Vector4.ZERO


func _exit_tree() -> void:
	_clear_shader_state()
