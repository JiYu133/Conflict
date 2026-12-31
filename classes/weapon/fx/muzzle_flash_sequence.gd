class_name MuzzleFlashSequence
extends Node3D

const FLASH_ANIMATION := &"flash"
const TARGET_FRAME_RATES := {"low": 30.0, "medium": 45.0, "high": 60.0}
# Preserve the lead-in and the initial burst before sampling the fade.
const OPENING_FRAME_COUNT := 2
const BURST_HOLD_SECONDS := 1.0 / 60.0

static var _animation_cache: Dictionary = {}

var _using_front_view: bool = false
var _sprite: AnimatedSprite3D
var _start_process_frame: int
var _elapsed: float = 0.0
var _frame_end_time: float = 0.0

@export_dir var side_frames_directory: String
@export_dir var front_frames_directory: String
@export_range(0.02, 0.2, 0.005) var animation_duration: float = 0.09
@export_range(0.00001, 0.004, 0.00001) var pixel_size: float = 0.0012
@export_range(0.0, 90.0, 1.0) var front_view_angle_deg: float = 32.0
@export var flash_modulate: Color = Color(2.4, 1.55, 0.8, 1.0)
var force_front_view: bool = false
var quality: String = "high"
var maximum_visibility_distance: float = 120.0


func _ready() -> void:
	# The controller positions the effect immediately after add_child(). Waiting
	# until the deferred call ensures camera-angle selection uses that transform.
	set_process(false)
	call_deferred("_start_playback")


func preload_frames() -> void:
	if force_front_view and not front_frames_directory.is_empty():
		_load_animation(front_frames_directory)
	else:
		_load_animation(side_frames_directory)
		_load_animation(front_frames_directory)


func _start_playback() -> void:
	var sprite_frames := _load_animation(_select_frames_directory())
	if not sprite_frames:
		queue_free()
		return

	var sprite := AnimatedSprite3D.new()
	sprite.name = "Sequence"
	sprite.sprite_frames = sprite_frames
	sprite.animation = FLASH_ANIMATION
	sprite.pixel_size = pixel_size
	sprite.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	sprite.shaded = false
	sprite.double_sided = true
	sprite.no_depth_test = false
	sprite.flip_h = _should_flip_side_view()
	sprite.modulate = flash_modulate
	sprite.render_priority = 2
	sprite.visibility_range_end = maximum_visibility_distance
	sprite.visibility_range_end_margin = minf(15.0, maximum_visibility_distance * 0.2)
	sprite.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	add_child(sprite)
	_sprite = sprite
	_start_process_frame = Engine.get_process_frames()
	_frame_end_time = _frame_time(0)
	set_process(true)


func _process(delta: float) -> void:
	if Engine.get_process_frames() == _start_process_frame:
		return
	_elapsed += delta
	if _elapsed < _frame_end_time:
		return

	var last_frame := _sprite.sprite_frames.get_frame_count(FLASH_ANIMATION) - 1
	if _sprite.frame == last_frame:
		queue_free()
		return

	var frame := _sprite.frame + 1
	_frame_end_time += _frame_time(frame)
	# Only skip overdue fade samples. The opening and the final frame each get
	# a render frame even when a single update spans multiple samples.
	while frame >= OPENING_FRAME_COUNT and frame < last_frame and _elapsed >= _frame_end_time:
		frame += 1
		_frame_end_time += _frame_time(frame)
	_sprite.frame = frame


func _frame_time(frame: int) -> float:
	var frames := _sprite.sprite_frames
	return frames.get_frame_duration(FLASH_ANIMATION, frame) / frames.get_animation_speed(FLASH_ANIMATION)


func _select_frames_directory() -> String:
	_using_front_view = false
	var selected_directory := side_frames_directory
	if force_front_view and not front_frames_directory.is_empty():
		_using_front_view = true
		return front_frames_directory
	var camera := get_viewport().get_camera_3d()
	if camera and not front_frames_directory.is_empty():
		var muzzle_forward := -global_basis.z.normalized()
		var to_camera := (camera.global_position - global_position).normalized()
		var front_threshold := cos(deg_to_rad(front_view_angle_deg))
		if absf(muzzle_forward.dot(to_camera)) >= front_threshold:
			selected_directory = front_frames_directory
			_using_front_view = true
	return selected_directory


func _should_flip_side_view() -> bool:
	if _using_front_view:
		return false
	var camera := get_viewport().get_camera_3d()
	if not camera:
		return true
	var muzzle_forward := -global_basis.z.normalized()
	# The source side-view sequences point left. Flip them whenever the weapon's
	# forward axis projects toward the camera's screen-right direction.
	return camera.global_basis.x.dot(muzzle_forward) > 0.0


func _load_animation(directory: String) -> SpriteFrames:
	if directory.is_empty():
		return null
	var duration := maxf(animation_duration, 0.02)
	var target_fps := float(TARGET_FRAME_RATES.get(quality, TARGET_FRAME_RATES["high"]))
	var cache_key := "%s|%s|%s" % [directory, target_fps, duration]
	if _animation_cache.has(cache_key):
		return _animation_cache[cache_key]

	var png_files: Array[String] = []
	for file_name in ResourceLoader.list_directory(directory):
		if file_name.get_extension().to_lower() == "png":
			png_files.append(file_name)
	png_files.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)

	var source_count := png_files.size()
	# Leave room for the opening, at least one fade sample and the final frame.
	var sample_count := mini(source_count, maxi(OPENING_FRAME_COUNT + 2, ceili(duration * target_fps)))
	var fade_sample_count := sample_count - OPENING_FRAME_COUNT - 1
	var fade_source_count := source_count - OPENING_FRAME_COUNT - 1
	var frames: Array[Texture2D] = []
	for sample_index in range(sample_count):
		var frame_index := sample_index
		if source_count > sample_count and sample_index >= OPENING_FRAME_COUNT:
			if sample_index == sample_count - 1:
				frame_index = source_count - 1
			else:
				# Sample early in each fade interval to catch the initial afterglow.
				var fade_progress := (sample_index - OPENING_FRAME_COUNT + 1.0 / 3.0) / fade_sample_count
				frame_index = OPENING_FRAME_COUNT + floori(fade_progress * fade_source_count)
		var texture := load(directory.path_join(png_files[frame_index])) as Texture2D
		if texture:
			frames.append(texture)
	if frames.is_empty():
		return null

	var frame_count := frames.size()
	var frame_time := duration / frame_count
	var lead_in_time := frame_time
	var burst_time := frame_time
	var fade_frame_time := frame_time
	var fade_frame_count := frame_count - OPENING_FRAME_COUNT - 1
	if source_count > frame_count and fade_frame_count > 0:
		# Keep the lead-in short and give the burst time to reach a 60 Hz render.
		# The fade uses the remaining time so the effect keeps its full duration.
		lead_in_time = duration / source_count
		burst_time = minf(maxf(lead_in_time, BURST_HOLD_SECONDS), duration / 3.0)
		fade_frame_time = (duration - lead_in_time - burst_time - frame_time) / fade_frame_count

	var sprite_frames := SpriteFrames.new()
	sprite_frames.remove_animation(&"default")
	sprite_frames.add_animation(FLASH_ANIMATION)
	sprite_frames.set_animation_speed(FLASH_ANIMATION, 1.0 / frame_time)
	sprite_frames.set_animation_loop(FLASH_ANIMATION, false)
	for index in range(frame_count):
		var display_time := frame_time
		if index == 0:
			display_time = lead_in_time
		elif index < OPENING_FRAME_COUNT:
			display_time = burst_time
		elif index < frame_count - 1:
			display_time = fade_frame_time
		sprite_frames.add_frame(FLASH_ANIMATION, frames[index], display_time / frame_time)
	_animation_cache[cache_key] = sprite_frames
	return sprite_frames
