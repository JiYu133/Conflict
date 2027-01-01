class_name AimTremorController
extends Node

const MAX_PRESSURE_TREMOR := 0.40
const MEDICAL_STRESS_BOOST := 0.15

## Produces an ADS hand pose from normalized physiological and stress inputs.
var _config: AimConfig
var _condition_provider: Callable
var _noise := FastNoiseLite.new()
var _phase := 0.0
var _combat_pressure := 0.0
var _intensity := 0.0


func initialize(config: AimConfig, condition_provider: Callable) -> void:
	_config = config if config else AimConfig.new()
	_condition_provider = condition_provider
	_noise.noise_type = FastNoiseLite.TYPE_PERLIN
	_noise.fractal_type = FastNoiseLite.FRACTAL_NONE
	_noise.frequency = 1.0
	_noise.seed = int(get_instance_id() & 0x7fffffff)


func add_near_miss_pressure(strength: float) -> void:
	if _config.tremor_enabled:
		_combat_pressure = minf(_combat_pressure + clampf(strength, 0.0, 1.0) * 0.75, 1.0)


func reset() -> void:
	_combat_pressure = 0.0
	_intensity = 0.0
	_phase = 0.0


func _process(delta: float) -> void:
	if not _config.tremor_enabled:
		reset()
		return
	_combat_pressure = move_toward(_combat_pressure, 0.0,
		delta / maxf(_config.tremor_pressure_recovery_time, 0.01))
	var condition: Vector2 = _condition_provider.call() if _condition_provider.is_valid() else Vector2.ZERO
	# Medical stress can saturate even when blood flow and oxygenation are normal.
	var medical := clampf(condition.x * (1.0 + MEDICAL_STRESS_BOOST * condition.y), 0.0, 1.0)
	var pressure := smoothstep(0.32, 0.95, _combat_pressure) * MAX_PRESSURE_TREMOR
	var target := maxf(medical, pressure)
	var blend_time := _config.tremor_attack_time if target > _intensity else _config.tremor_release_time
	_intensity = move_toward(_intensity, target, delta / maxf(blend_time, 0.01))
	if _intensity > 0.0:
		_phase += delta * _config.tremor_noise_rate


func get_tremor_pose(ads_blend: float) -> Transform3D:
	var weight := _intensity * clampf(ads_blend, 0.0, 1.0)
	if not _config.tremor_enabled or weight <= 0.0:
		return Transform3D.IDENTITY
	var sample := Vector3(_noise.get_noise_2d(_phase, 11.7),
		_noise.get_noise_2d(_phase, 29.4), _noise.get_noise_2d(_phase, 53.1))
	var position := _config.tremor_position * sample * weight
	var rotation := _config.tremor_rotation_degrees * sample * (weight * PI / 180.0)
	return Transform3D(Basis.from_euler(rotation), position)
