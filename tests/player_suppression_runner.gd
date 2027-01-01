extends Node3D

const SUPPRESSION := preload("res://classes/combat/projectile_suppression.gd")

var _player: BasePlayer
var _effects: PlayerScreenEffects
var _ballistics: BallisticProjectileSystem
var _shooter := Node3D.new()
var _barrel := BarrelConfig.new()
var _failures := 0
var _hits := 0
var _breath_intensity := 0.0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var ui := CanvasLayer.new()
	ui.name = "UI"
	add_child(ui)
	add_child(_shooter)
	_player = BasePlayer.new()
	_player.name = "LocalPlayer"
	add_child(_player)
	_check(_player.collision_layer == PhysicsLayers.PLAYER_BODY, "uses the same capsule layer as the game map")
	_player.movement_controller.set_physics_process(false)
	_player.health_system.set_physical_damage_enabled(false)
	_player.health_system.damage_taken.connect(func(_info): _hits += 1)
	_effects = _player.screen_effects
	_effects.set_process(false)
	# Use a deterministic test environment with multiple segments per shot.
	var environment := BallisticEnvironmentConfig.new()
	environment.gravity_mps2 = 0.0
	environment.max_step_distance_m = 0.5
	environment.max_range_m = 24.0
	_ballistics = BallisticProjectileSystem.new()
	_ballistics.set_environment(environment)
	add_child(_ballistics)
	var collider := _box(_player, Vector3(0.0, 0.9, 0.0), Vector3(0.5, 1.4, 0.5), PhysicsLayers.CHARACTER)
	await _physics_frames(3)
	var vignette := ui.get_node_or_null("SuppressionVignetteRect") as ColorRect
	_check(vignette != null and vignette.z_index < 0, "vignette is behind the HUD")
	_test_stamina_and_pain()
	_test_console_preview()
	await _test_world_layer_target()

	for ballistic in [false, true]:
		var label := "ballistic" if ballistic else "hitscan"
		_effects.reset_suppression()
		await _fire(ballistic, 3.0)
		_check(_peak() == 0.0, label + ": distant miss has no effect")
		await _fire(ballistic, 2.1)
		var outer_pass := _peak()
		_check(outer_pass > 0.0, label + ": near pass outside the old range contributes")
		_effects.reset_suppression()
		await _fire(ballistic, 1.4)
		var weak := _peak()
		_check(weak > outer_pass, label + ": contribution falls off toward the outer edge")
		_effects.reset_suppression()
		await _fire(ballistic, 0.75)
		var close := _peak()
		_check(close > weak and close <= PlayerScreenEffects.SUPPRESSION_PER_SHOT,
			label + ": closer is stronger and one shot counts once")
		await _fire(ballistic, 0.75)
		_check(is_equal_approx(_peak(), close * 2.0), label + ": separate near misses stack")
		_test_envelope(vignette)

		_effects.reset_suppression()
		var hits_before := _hits
		await _fire(ballistic, 0.0)
		_check(_hits > hits_before and _peak() == 0.0, label + ": direct hit triggers only injury feedback")
		_check(_effects.get("_hit_intensity") > 0.0, label + ": direct hit still triggers screen feedback")
		var cover := _box(self, Vector3(0.4, 0.9, 0.0), Vector3(0.15, 3.0, 5.0), PhysicsLayers.WORLD)
		await _physics_frames(2)
		await _fire(ballistic, 0.75)
		_check(_peak() == 0.0, label + ": parallel fire across cover causes no suppression")
		_effects.add_suppression(1.0)
		_effects._process(0.2)
		await _fire(ballistic, 0.75)
		_effects._process(0.24)
		_check(is_equal_approx(_peak(), PlayerScreenEffects.SUPPRESSION_PER_SHOT)
			and _effects.get("_suppression_current") < _peak(), label + ": cover lets existing suppression fade")
		_effects.reset_suppression()
		cover.position = Vector3(0.75, 0.9, 0.65)
		(cover.get_child(0) as CollisionShape3D).shape = _box_shape(Vector3(1.2, 3.0, 0.1))
		await _physics_frames(2)
		await _fire(ballistic, 0.75)
		_check(_peak() == 0.0, label + ": nearby impact before closest approach causes no suppression")
		cover.queue_free()
		await _physics_frames(2)
		var own_source := Node3D.new()
		_player.add_child(own_source)
		await _fire(ballistic, 0.75, own_source)
		_check(_peak() == 0.0, label + ": own shot is ignored")
		own_source.queue_free()

	_test_pending_cancellation(collider)
	_player.queue_free()
	ui.queue_free()
	await get_tree().process_frame
	await _test_game_map()
	print(JSON.stringify({"status": "passed" if _failures == 0 else "failed", "failed": _failures}))
	get_tree().quit(0 if _failures == 0 else 1)


func _test_stamina_and_pain() -> void:
	_player.stamina_system.breath_intensity_changed.connect(func(value: float): _breath_intensity = value)
	_player.stamina_system.stamina = 0.0
	_player.stamina_system._physics_process(0.0)
	_effects._process(0.1)
	_check(_breath_intensity > 0.0, "exhaustion still emits panting intensity")
	_check(_peak() == 0.0 and _effects.get("_blur_base_target") == 0.0, "exhaustion has no visual feedback")
	_player.health_system.pain_changed.emit(1.0)
	_effects._process(0.1)
	_check(_effects.get("_blur_base") > 0.0, "pain still blurs the screen")
	_effects.clear_debug_effects()


func _test_world_layer_target() -> void:
	# Preserve the reproduction from the shipped map before separating the
	# layers: a target registered as WORLD must not provide its own cover.
	_player.collision_layer = PhysicsLayers.WORLD
	await _physics_frames(2)
	await _fire(false, 0.75)
	_check(_peak() > 0.0, "a capsule on the world layer cannot block its own suppression")
	_player.collision_layer = PhysicsLayers.PLAYER_BODY
	_effects.reset_suppression()
	await _physics_frames(2)


func _test_console_preview() -> void:
	if not OS.is_debug_build():
		return
	var console = _player.console_system
	_check(console._run_command("screen_suppression", ["1"]).get("ok", false) and _peak() > 0.0,
		"debug command previews suppression")
	_check(console._run_command("screen_clear", []).get("ok", false) and _peak() == 0.0,
		"debug clear also clears suppression")


func _test_envelope(vignette: ColorRect) -> void:
	_effects._process(0.075)
	var rising: float = _effects.get("_suppression_current")
	_check(rising > 0.0 and rising < _peak(), "vignette rises instead of jumping to peak")
	_effects._process(0.08)
	_check(is_equal_approx(_effects.get("_suppression_current"), _peak()), "reaches peak in about 0.15 s")
	for i in range(5):
		_effects.add_suppression(1.0)
	_check(is_equal_approx(_peak(), PlayerScreenEffects.SUPPRESSION_MAX), "repeated shots stack to cap")
	_effects._process(0.34)
	_check(is_equal_approx(_effects.get("_suppression_current"), _peak()), "vignette holds for 0.35 s")
	_effects._process(0.9)
	var fading: float = _effects.get("_suppression_current")
	_check(fading > 0.0 and fading < _peak(), "vignette fades gradually")
	_effects._process(0.77)
	_check(_peak() == 0.0 and (vignette == null or not vignette.visible), "vignette clears after about 2 s")


func _test_pending_cancellation(collider: StaticBody3D) -> void:
	var space := get_world_3d().direct_space_state
	var targets := SUPPRESSION.collect_targets(_shooter, get_world_3d(), [])
	var from := Vector3(0.75, 0.9, 2.0)
	var to := Vector3(0.75, 0.9, -2.0)
	SUPPRESSION.record_segment(targets, space, from, to, null)
	_check(not targets.is_empty() and targets[0]["strength"] > 0.0, "near pass is pending")
	SUPPRESSION.record_segment(targets, space, to, collider.global_position, _player)
	SUPPRESSION.finish_shot(targets)
	_check(_peak() == 0.0, "a later direct hit cancels a pending near pass from the same shot")
	targets = SUPPRESSION.collect_targets(_shooter, get_world_3d(), [])
	SUPPRESSION.record_segment(targets, space, from, to, null)
	_effects.add_suppression(1.0)
	_player.is_alive = false
	_check(_peak() == 0.0, "death clears suppression immediately")
	_player.is_alive = true
	SUPPRESSION.finish_shot(targets)
	_check(_peak() == 0.0, "respawn ignores shots from the previous life")


func _test_game_map() -> void:
	# The simplified fixture has no authored bones. Exercise the real map and
	# equipped barrel too, including the screen effect's automatic frame update.
	var map := (load("res://assets/map/TestMap.tscn") as PackedScene).instantiate() as Node3D
	# The grass scatter preview launches workers unrelated to this physics test.
	var grass_scatter := map.get_node_or_null("ScatterGrassTrial")
	if grass_scatter:
		grass_scatter.free()
	add_child(map)
	var player := map.get_node("CharacterBody3D") as BasePlayer
	player.movement_controller.set_physics_process(false)
	var effects: PlayerScreenEffects = player.screen_effects
	var weapon := player.weapon_manager.current_weapon
	var barrel := weapon.get_attachment_config(BarrelConfig) as BarrelConfig if weapon else null
	_check(barrel != null, "TestMap: player equips the production barrel")
	if not barrel:
		map.queue_free()
		return
	await _physics_frames(5)
	var capsule := player.collision_controller.get_collision_shape()
	var path_point := capsule.global_position + Vector3.LEFT * 0.85
	var origin := path_point + Vector3.BACK * 2.0
	# Stop the shot after the near pass, so the flight can be resolved promptly.
	_box(map, map.to_local(path_point + Vector3.FORWARD * 2.0), Vector3(0.6, 0.6, 0.1), PhysicsLayers.WORLD)
	await _physics_frames(2)
	var vignette := map.get_node_or_null("UI/SuppressionVignetteRect") as ColorRect
	_check(vignette != null, "TestMap: creates a vignette on the map UI")
	if vignette:
		var material := vignette.material as ShaderMaterial
		for ballistic in [false, true]:
			var label := "TestMap ballistic" if ballistic else "TestMap hitscan"
			effects.reset_suppression()
			player.aim_tremor_controller.reset()
			if ballistic:
				_ballistics.spawn(origin, Vector3.FORWARD, barrel, _shooter, [], map.get_world_3d())
			else:
				Projectile.fire_hitscan(origin, Vector3.FORWARD, barrel, _shooter, map.get_world_3d())
			await _physics_frames(12)
			_check(vignette.is_visible_in_tree() and float(material.get_shader_parameter("strength")) > 0.05,
				label + ": a near miss reaches the real overlay and sets visible strength")
			_check(not player.aim_tremor_controller.get_tremor_pose(1.0).is_equal_approx(Transform3D.IDENTITY),
				label + ": the same near miss creates pressure for the ADS tremor")
	map.queue_free()
	await get_tree().process_frame


func _fire(ballistic: bool, x: float, source: Node = null) -> void:
	if not source:
		source = _shooter
	var origin := Vector3(x, 0.9, 6.0)
	if ballistic:
		_ballistics.spawn(origin, Vector3.FORWARD, _barrel, source, [], get_world_3d())
		await _physics_frames(8)
		_check(_ballistics.get_active_bullet_count() == 0, "test shot resolved")
	else:
		Projectile.fire_hitscan(origin, Vector3.FORWARD, _barrel, source, get_world_3d())


func _box(parent: Node3D, pos: Vector3, box_size: Vector3, layer: int) -> StaticBody3D:
	var body := StaticBody3D.new()
	body.position = pos
	body.collision_layer = layer
	var shape := CollisionShape3D.new()
	shape.shape = _box_shape(box_size)
	body.add_child(shape)
	parent.add_child(body)
	return body


func _box_shape(box_size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = box_size
	return shape


func _peak() -> float:
	return _effects.get("_suppression_peak")


func _physics_frames(count: int) -> void:
	for i in range(count):
		await get_tree().physics_frame


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)
