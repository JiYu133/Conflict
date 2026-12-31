class_name RecoilComponent
extends Node

signal physical_recoil_applied(recoil_data: Dictionary)

# Physics-driven recoil component.
# Each shot adds angular velocity from RecoilPhysicsModel; a damped spring
# then returns the weapon's angular offset to zero.

const MAX_OFFSET_RAD := 0.6

var config: WeaponConfig
var attachment_manager: AttachmentManager
var physics_model: RecoilPhysicsModel

var _pitch: float = 0.0
var _pitch_velocity: float = 0.0
var _yaw: float = 0.0
var _yaw_velocity: float = 0.0
var _control_multiplier: float = 1.0


func initialize(cfg: WeaponConfig, am: AttachmentManager = null) -> void:
	config = cfg
	attachment_manager = am
	physics_model = RecoilPhysicsModel.new()
	rebuild_physics()
	GlobalLogger.debug("RecoilComponent", "Initialized physics recoil for: " + cfg.weapon_name)


func rebuild_physics() -> void:
	if not physics_model:
		physics_model = RecoilPhysicsModel.new()
	physics_model.rebuild(config, attachment_manager)
	reset()


func apply_recoil(control_multiplier: float = 1.0) -> void:
	if not physics_model:
		return
	_control_multiplier = control_multiplier
	var shot := physics_model.get_shot_impulse()
	var angular_impulse: Vector2 = shot["angular_velocity"]
	_pitch_velocity += angular_impulse.x
	_yaw_velocity += angular_impulse.y
	physical_recoil_applied.emit(shot)


func set_control_multiplier(value: float) -> void:
	_control_multiplier = value


func reset() -> void:
	_pitch = 0.0
	_pitch_velocity = 0.0
	_yaw = 0.0
	_yaw_velocity = 0.0


func _process(delta: float) -> void:
	if not physics_model:
		return

	var control := physics_model.get_control()
	var stiffness := control.x * maxf(_control_multiplier, 0.05)
	var damping := control.y * maxf(_control_multiplier, 0.05)
	var inv_inertia_pitch := 1.0 / maxf(physics_model.inertia_pitch, 0.05)
	var inv_inertia_yaw := 1.0 / maxf(physics_model.inertia_yaw, 0.05)

	# Resolve the short recoil response at low render frame rates too.
	var inv_inertia := maxf(inv_inertia_pitch, inv_inertia_yaw)
	var damping_rate := damping * inv_inertia
	var step_limit := 3.2 / maxf(damping_rate + sqrt(damping_rate * damping_rate + 4.0 * stiffness * inv_inertia), 1.0)
	var steps := maxi(1, ceili(delta / minf(step_limit, 1.0 / 120.0)))
	var step := delta / steps
	for i in steps:
		_pitch_velocity -= (stiffness * _pitch + damping * _pitch_velocity) * inv_inertia_pitch * step
		_yaw_velocity -= (stiffness * _yaw + damping * _yaw_velocity) * inv_inertia_yaw * step
		_pitch = clampf(_pitch + _pitch_velocity * step, -MAX_OFFSET_RAD, MAX_OFFSET_RAD)
		_yaw = clampf(_yaw + _yaw_velocity * step, -MAX_OFFSET_RAD, MAX_OFFSET_RAD)


## Weapon-local pitch and yaw in radians.
func get_angular_offset() -> Vector2:
	return Vector2(_pitch, _yaw)


func get_physics_snapshot() -> Dictionary:
	if not physics_model:
		return {}
	return physics_model.get_snapshot()


func get_recoil_offset() -> float:
	return rad_to_deg(_pitch)


func get_recoil_horizontal_offset() -> float:
	return rad_to_deg(_yaw)
