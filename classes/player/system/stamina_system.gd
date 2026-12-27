class_name StaminaSystem
extends Node

## Defaults to the shared logger; callers may inject another LoggerService.
var _logger: LoggerService = GlobalLogger

# ============================================================
# 体力子系统
# 功能：跟踪玩家体力值，依据运动状态消耗/恢复体力，
#       管理耗尽状态，向移动/医疗系统暴露惩罚乘数。
# 数据流：
#   MovementController 冲刺状态与实际地面移动 → 每帧计算消耗/恢复
#   MovementController.jumped → 即时扣除跳跃消耗
#   HealthSystem.can_sprint / get_aim_stability_multiplier 查询本系统
# ============================================================

# 信号 ────────────────────────────────────────────────────────
## 体力百分比变化（0.0–1.0）
signal stamina_changed(pct: float)
## 体力耗尽
signal became_exhausted
## 从耗尽状态恢复
signal recovered_from_exhaustion
## 喘气强度变化（0.0 = 正常，>0 = 需要喘气，由音效系统消费）
signal breath_intensity_changed(intensity: float)

# 公开属性 ────────────────────────────────────────────────────
var stamina: float = 100.0
var max_stamina: float = 100.0

# 私有 ─────────────────────────────────────────────────────────
var _player: BasePlayer = null
var _config: StaminaConfig = null
var _is_exhausted: bool = false
var _recovery_timer: float = 0.0
var _carry_weight_kg: float = 0.0
var _prone_roll_chain_count: int = 0
var _prone_roll_chain_timer: float = 0.0
var _prev_low_breath: bool = false  # 上一帧是否处于低体力喘气状态

# 初始化 ────────────────────────────────────────────────────────
func initialize(player: BasePlayer, config: StaminaConfig) -> void:
	_player = player
	_config = config if config else StaminaConfig.new()
	max_stamina = _config.max_stamina
	stamina = max_stamina

	# 复活时重置体力
	if _player:
		_player.revived.connect(_on_player_revived)

	_logger.info("StaminaSystem", "Initialized. max_stamina=%.1f" % max_stamina)

# 生命周期 ──────────────────────────────────────────────────────
func _physics_process(delta: float) -> void:
	if not _config or not _player or not _player.is_alive:
		return
	if _prone_roll_chain_timer > 0.0:
		_prone_roll_chain_timer -= delta
		if _prone_roll_chain_timer <= 0.0:
			_prone_roll_chain_count = 0

	# 1. 每帧重算动态上限（肺部伤情可能在任意时刻改变）
	var new_max := _config.max_stamina * _compute_breathing_factor()
	if new_max != max_stamina:
		max_stamina = new_max
		stamina = minf(stamina, max_stamina)

	var prev_stamina := stamina

	# 2. 消耗或恢复
	var movement := _player.movement_controller
	var sprinting := movement != null and movement.is_sprinting()
	var cost_per_sec := _config.sprint_cost_per_sec if sprinting else _get_stance_cost_per_sec()
	if sprinting or cost_per_sec > 0.0:
		_recovery_timer = 0.0
		stamina = maxf(0.0, stamina - cost_per_sec * get_movement_cost_multiplier() * delta)
	elif _player.is_on_floor() and _has_horizontal_displacement():
		_recovery_timer = 0.0
		stamina = minf(max_stamina, stamina + _config.recovery_rate_walk * delta)
	else:
		_recovery_timer += delta
		if _recovery_timer >= _config.recovery_delay:
			stamina = minf(max_stamina, stamina + _config.recovery_rate_idle * delta)

	# 3. 耗尽状态机
	if not _is_exhausted and stamina <= _config.exhaustion_threshold:
		_is_exhausted = true
		became_exhausted.emit()
		_logger.debug("StaminaSystem", "Exhausted!")
	elif _is_exhausted and stamina >= _config.recovery_threshold and not sprinting:
		_is_exhausted = false
		recovered_from_exhaustion.emit()
		_logger.debug("StaminaSystem", "Recovered from exhaustion.")

	# 4. 发信号（仅在值变化时）
	if stamina != prev_stamina:
		stamina_changed.emit(get_stamina_pct())

	# 5. 喘气信号：低于阈值时发出，穿越阈值时发一次（上升/下降各一次）
	var pct := get_stamina_pct()
	var low_breath := pct < _config.breath_signal_threshold
	if low_breath != _prev_low_breath:
		_prev_low_breath = low_breath
		breath_intensity_changed.emit(1.0 - pct if low_breath else 0.0)


# 公开查询 API ──────────────────────────────────────────────────

func is_exhausted() -> bool:
	return _is_exhausted

func get_stamina_pct() -> float:
	if max_stamina <= 0.0:
		return 0.0
	return stamina / max_stamina

## 耗尽时降低瞄准稳定性（由 HealthSystem.get_aim_stability_multiplier 消费）
func get_aim_stability_multiplier() -> float:
	return _config.exhausted_aim_penalty if _is_exhausted else 1.0

## 耗尽时降低换弹速度（由武器系统后续消费）
func get_reload_speed_multiplier() -> float:
	return _config.exhausted_reload_speed_mult if _is_exhausted else 1.0

## 体力是否允许冲刺（耗尽禁止 + 阈值禁止）
func allows_sprint() -> bool:
	if _is_exhausted and _config.exhausted_disable_sprint:
		return false
	if _config.sprint_disable_below > 0.0 and get_stamina_pct() < _config.sprint_disable_below:
		return false
	return true

## 体力是否允许跳跃（耗尽禁止）
func allows_jump() -> bool:
	if _is_exhausted and _config.exhausted_disable_jump:
		return false
	return true

## 设置当前武器/负重重量（kg）。重量变化后下一帧立即影响运动消耗。
func set_carry_weight(kg: float) -> void:
	_carry_weight_kg = maxf(kg, 0.0)


func get_carry_weight_kg() -> float:
	return _carry_weight_kg


## 返回运动耐力消耗倍率。低于参考重量时保持基础消耗，避免轻武器改变原有平衡。
func get_movement_cost_multiplier() -> float:
	if not _config:
		return 1.0
	var excess_weight := maxf(_carry_weight_kg - _config.carry_weight_reference_kg, 0.0)
	return minf(
		1.0 + excess_weight * _config.carry_weight_cost_per_kg,
		maxf(_config.carry_weight_max_multiplier, 1.0)
	)


# 动作消耗 ────────────────────────────────────────────────────────

func on_jumped() -> void:
	stamina = maxf(0.0, stamina - _config.jump_cost * get_movement_cost_multiplier())
	stamina_changed.emit(get_stamina_pct())

func get_prone_roll_cost() -> float:
	return minf(_config.prone_roll_base_cost + _config.prone_roll_increment_cost * _prone_roll_chain_count, _config.prone_roll_max_cost) if _config else 12.0

func allows_prone_roll() -> bool:
	return stamina >= get_prone_roll_cost()

func consume_prone_roll() -> bool:
	if not allows_prone_roll():
		return false
	stamina = maxf(0.0, stamina - get_prone_roll_cost())
	_prone_roll_chain_count += 1
	_prone_roll_chain_timer = 1.0
	if _player and _player.movement_controller and _player.movement_controller._config:
		_prone_roll_chain_timer = _player.movement_controller._config.prone_roll_chain_reset_time
	stamina_changed.emit(get_stamina_pct())
	return true


# 私有 ──────────────────────────────────────────────────────────

func _has_horizontal_displacement() -> bool:
	var real_velocity := _player.get_real_velocity()
	return Vector2(real_velocity.x, real_velocity.z).length_squared() > 0.01


## 半蹲和姿态过渡消耗优先于步行/静止恢复。
func _get_stance_cost_per_sec() -> float:
	var controller := _player.stance_controller
	if not controller:
		return 0.0
	if controller.is_prone_transitioning():
		return _config.stance_cost_per_sec * _config.prone_transition_cost_multiplier
	var stance := controller.get_stance_value()
	if not controller.is_prone() and (controller.is_stance_transitioning() or (stance > 0.05 and stance < 0.99)):
		return stance * _config.stance_cost_per_sec * _config.crouch_cost_multiplier
	return 0.0


## 根据肺部呼吸效率计算体力上限缩放因子。
## breathing_effectiveness 由 HealthSystem.vitals 维护（1.0 = 完好，0.0 = 完全受损）。
## 线性映射到 [breathing_stamina_min_factor, 1.0]。
func _compute_breathing_factor() -> float:
	if not _player or not _player.health_system or not _player.health_system.vitals:
		return 1.0
	var be: float = _player.health_system.vitals.breathing_effectiveness
	# be 已在 HealthSystem 中 clamp 到 [0, 1]
	return lerp(_config.breathing_stamina_min_factor, 1.0, be)


func _on_player_revived() -> void:
	stamina = _config.max_stamina * _compute_breathing_factor()
	max_stamina = stamina
	_is_exhausted = false
	_recovery_timer = 0.0
	stamina_changed.emit(get_stamina_pct())
	_logger.info("StaminaSystem", "Reset on revive.")
