class_name BasePlayer
extends CharacterBody3D

## 玩家实体的组合根，装配组件并协调跨组件的生命周期。

const SETTINGS_SERVICE_SCRIPT := preload("res://classes/services/settings_service.gd")
const CONTROL_STATE_SCRIPT := preload("res://classes/player/system/player_control_state.gd")
const DEATH_BLOOD_EFFECT_SCRIPT := preload("res://classes/player/medical/death_blood_effect.gd")
const WEAPON_DROP_SYSTEM_SCRIPT := preload("res://classes/player/system/weapon_drop_system.gd")
const GRASS_CONTACT_SCRIPT := preload("res://classes/player/system/player_grass_contact.gd")
const AIM_TREMOR_CONTROLLER_SCRIPT := preload("res://classes/player/controller/aim_tremor_controller.gd")

enum Faction { RU, UA, None }

signal died
signal revived
signal ai_runtime_ready
signal near_miss_received(strength: float)
@warning_ignore("unused_signal")
signal faction_changed(new_faction: Faction)

@export_group("Configuration")
@export var player_config: PlayerConfig
## AIPlayer 使用的完整 AI 配置包。
@export var ai_config: AIConfig

@export_group("State")
@export var is_ai_player: bool = false
@export var ai_player_id: int = -1
@export var ai_display_name: String = ""
@export var is_alive: bool = true:
	set(value):
		if is_alive == value:
			return
		is_alive = value
		_near_miss_epoch += 1
		# Control loss can cancel ADS before the died signal is emitted.
		if not value and weapon_drop_system:
			weapon_drop_system.drop_current_weapon()
		if control_state:
			control_state.set_alive(value)
		if value:
			revived.emit()
		else:
			died.emit()

@export var controllable: bool = true:
	set(value):
		_controllable_fallback = value
		if control_state:
			control_state.set_base_enabled(value)
	get:
		return control_state.is_controllable() if control_state else (is_alive and _controllable_fallback)
@export var faction: Faction = Faction.None

## 从开始切换到布娃娃到恢复角色期间，暂停正常移动。
var is_ragdolled: bool = false

enum RescueStatus { NONE, INCAPACITATED, UNCONSCIOUS }

var _medically_unconscious := false
var _rescue_dragged := false

const CONTROL_LOCK_PAUSE := "pause_menu"
const CONTROL_LOCK_FREE_CAMERA := "free_camera"
const CONTROL_LOCK_WEAPON_MOD := "weapon_mod_menu"
const CONTROL_LOCK_MEDICAL_INCAPACITATION := "unconscious"
const CONTROL_LOCK_UNCONSCIOUS := CONTROL_LOCK_MEDICAL_INCAPACITATION
const CONTROL_LOCK_SETTINGS := "settings_menu"
const MOUSE_OWNER_CAMERA := "player_camera"
const CONTROL_LOCK_CONSOLE := "console"
const CONTROL_LOCK_RADIAL_MENU := "radial_menu"
const NEAR_MISS_TARGET_GROUP := &"local_near_miss_target"
var _near_miss_epoch: int = 0
const CONTROL_LOCK_MEDICAL := "medical_treatment"

var control_state: PlayerControlState
var _controllable_fallback: bool = true

## 可注入玩家日志实现。
var _logger: LoggerService = GlobalLogger

var stance_controller: StanceController
var model_manager: PlayerModelManager
var look_controller: PlayerLookController
var camera_controller: PlayerCameraController
var weapon_presentation_controller: WeaponPresentationController
var aim_breathing_controller: AimBreathingController
var aim_tremor_controller: AIM_TREMOR_CONTROLLER_SCRIPT
var weapon_obstruction_detector: WeaponObstructionDetector
var optic_render_controller: OpticRenderController
var ragdoll_system: PlayerRagdollSystem
var movement_controller: PlayerMovementController
var collision_controller: PlayerCollisionController
var ik_rig: IKRig
var spine_aim_controller: SpineAimController
var lean_controller: PlayerLeanController
var weapon_manager: WeaponManager
var weapon_feedback: PlayerWeaponFeedback
var weapon_drop_system: WeaponDropSystem
var animation_controller: PlayerAnimationController
var turn_controller: PlayerTurnController
var health_system: HealthSystem
var death_blood_effect: DeathBloodEffect
var combat_effects: CombatEffects
var stamina_system: StaminaSystem
var audio_controller: PlayerAudioController
var force_receiver: ForceReceiver
var screen_effects
var settings_service
var ui_layer: PlayerUILayer
var settings_menu
var pause_menu
var weapon_mod_menu
var free_camera_controller: FreeCameraController
var console_system: ConsoleSystem
var radial_menu_service
var medical_treatment_component: MedicalTreatmentComponent

## AI models and loadouts can be queued by AIPlayerManager so several bots do
## not all instantiate their expensive scene trees on the same frame.
var defer_ai_model_load: bool = false
var _ai_model_load_started: bool = false
var _ai_runtime_ready: bool = false
var _ai_test_fire_override: int = -1 # -1=AI control, 0=forced release, 1=forced press


# 初始化与模型加载

func _ready() -> void:
	_initialize_subsystems()
	_create_subsystem(GRASS_CONTACT_SCRIPT.new(), "GrassContact")

	# 物理参数：防止无输入时滑行
	floor_stop_on_slope = true
	floor_max_angle = deg_to_rad(45.0)

	# 加载配置中的模型
	if player_config and player_config.model_scene:
		if is_ai_player:
			if not defer_ai_model_load:
				begin_deferred_model_load.call_deferred()
		else:
			model_manager.load_model(player_config)
	elif is_ai_player:
		_mark_ai_runtime_ready()


func _notification(what: int) -> void:
	if what == NOTIFICATION_APPLICATION_FOCUS_OUT:
		if look_controller:
			look_controller.cancel_incapacitated_look_motion()
		if lean_controller:
			lean_controller.reset()
			camera_controller.apply_lean_pose(0.0)


func _exit_tree() -> void:
	_near_miss_epoch += 1
	_rescue_dragged = false
	if is_instance_valid(look_controller):
		look_controller.reset_incapacitated_look()
	if is_instance_valid(aim_tremor_controller):
		aim_tremor_controller.reset()


func get_near_miss_epoch() -> int:
	return _near_miss_epoch


func notify_near_miss(strength: float) -> void:
	if is_alive:
		near_miss_received.emit(strength)


func begin_deferred_model_load() -> void:
	if _ai_model_load_started or _ai_runtime_ready:
		return
	_ai_model_load_started = true
	if is_inside_tree() and player_config and player_config.model_scene:
		model_manager.load_model(player_config)
		if not model_manager.model_node:
			_mark_ai_runtime_ready()
	else:
		_mark_ai_runtime_ready()


func is_ai_runtime_ready() -> bool:
	return _ai_runtime_ready


# 子系统初始化

func _initialize_subsystems() -> void:
	_logger.info("Player", "Initializing player subsystems.")
	assert(not is_instance_valid(control_state), "Player subsystems are already initialized.")
	_create_core_subsystems()
	_initialize_controllers()
	_initialize_combat_feedback()
	_create_ui_subsystems()
	_connect_signals()


func _create_core_subsystems() -> void:
	control_state = _create_subsystem(CONTROL_STATE_SCRIPT.new(), "ControlState") as PlayerControlState
	control_state.set_alive(is_alive)
	control_state.set_base_enabled(_controllable_fallback)
	settings_service = _create_subsystem(SETTINGS_SERVICE_SCRIPT.new(), "SettingsService")
	model_manager = _create_subsystem(PlayerModelManager.new(), "ModelManager")
	look_controller = _create_subsystem(PlayerLookController.new(), "LookController") as PlayerLookController
	camera_controller = _create_subsystem(PlayerCameraController.new(), "CameraController")
	if not is_ai_player:
		optic_render_controller = _create_subsystem(OpticRenderController.new(), "OpticRenderController") as OpticRenderController
	ragdoll_system = _create_subsystem(PlayerRagdollSystem.new(), "RagdollSystem")
	stance_controller = _create_subsystem(StanceController.new(), "StanceController")
	movement_controller = _create_subsystem(PlayerMovementController.new(), "MovementController")
	collision_controller = _create_subsystem(PlayerCollisionController.new(), "CollisionController")
	ik_rig = _create_subsystem(IKRig.new(), "IKRig") as IKRig
	spine_aim_controller = _create_subsystem(SpineAimController.new(), "SpineAimController")
	if not is_ai_player:
		lean_controller = PlayerLeanController.new(player_config.lean_config if player_config else null)
	weapon_manager = _create_subsystem(WeaponManager.new(), "WeaponManager")
	weapon_presentation_controller = _create_subsystem(WeaponPresentationController.new(), "WeaponPresentationController") as WeaponPresentationController
	aim_breathing_controller = _create_subsystem(AimBreathingController.new(), "AimBreathingController") as AimBreathingController
	aim_tremor_controller = _create_subsystem(AIM_TREMOR_CONTROLLER_SCRIPT.new(), "AimTremorController") as AIM_TREMOR_CONTROLLER_SCRIPT
	weapon_obstruction_detector = _create_subsystem(WeaponObstructionDetector.new(), "WeaponObstructionDetector") as WeaponObstructionDetector
	weapon_drop_system = _create_subsystem(WEAPON_DROP_SYSTEM_SCRIPT.new(), "WeaponDropSystem") as WeaponDropSystem
	animation_controller = _create_subsystem(PlayerAnimationController.new(), "AnimationController")
	# Prepare pose weights before the composition root forwards them to spine and IK.
	animation_controller.process_priority = -5
	turn_controller = _create_subsystem(PlayerTurnController.new(), "TurnController")
	health_system = _create_subsystem(HealthSystem.new(), "HealthSystem")
	stamina_system = _create_subsystem(StaminaSystem.new(), "StaminaSystem")
	audio_controller = _create_subsystem(PlayerAudioController.new(), "PlayerAudioController") as PlayerAudioController
	force_receiver = _create_subsystem(ForceReceiver.new(), "ForceReceiver") as ForceReceiver


func _initialize_controllers() -> void:
	settings_service.initialize()
	look_controller.initialize(
		self,
		player_config.camera_config if player_config else null,
		settings_service
	)

	stance_controller.initialize(self, player_config)

	camera_controller.initialize(
		self,
		model_manager,
		player_config.model_config if player_config else null,
		player_config.camera_config if player_config else null,
		settings_service,
		not is_ai_player,
		look_controller
		)

	movement_controller.initialize(
		self,
		player_config,
		camera_controller
	)
	turn_controller.initialize(
		self, look_controller, movement_controller, animation_controller,
		player_config.movement_config if player_config else null
	)

	_initialize_weapon_controllers()


func _initialize_weapon_controllers() -> void:
	weapon_presentation_controller.initialize(_get_weapon_presentation_state)
	var aim_config := player_config.aim_config if player_config else null
	camera_controller.set_aim_config(aim_config)
	aim_breathing_controller.initialize(aim_config, _get_aim_breathing_state)
	aim_tremor_controller.initialize(aim_config, health_system.get_aim_tremor_factors)
	camera_controller.ads_blend_changed.connect(animation_controller.set_ads_idle_blend)
	aim_breathing_controller.process_priority = -10
	aim_tremor_controller.process_priority = -10
	weapon_manager.weapon_changed.connect(weapon_presentation_controller.bind_weapon)
	camera_controller.set_weapon_presentation_controller(weapon_presentation_controller)
	weapon_obstruction_detector.initialize(self, _get_weapon_probe_origin, _get_weapon_probe_muzzle,
		weapon_presentation_controller.get_obstruction_probe_radius)
	weapon_obstruction_detector.obstruction_changed.connect(_on_weapon_obstruction_changed)
	weapon_manager.set_fire_gate(_can_fire_weapon)
	# Advance ADS before animation and weapon presentation read the blend.
	camera_controller.process_priority = -20
	if optic_render_controller:
		optic_render_controller.process_priority = 100

	ik_rig.initialize(
		self,
		model_manager,
		player_config.ik_config if player_config else null,
		weapon_presentation_controller
	)

	weapon_manager.set_camera_controller(camera_controller)
	weapon_manager.set_settings_service(settings_service)
	if optic_render_controller:
		optic_render_controller.initialize(self, weapon_manager, camera_controller)
		ik_rig.arms_processed.connect(optic_render_controller.refresh_render)
	weapon_drop_system.initialize(self, weapon_manager)


func _initialize_combat_feedback() -> void:
	health_system.initialize(
		self,
		player_config.health_config if player_config else null
	)
	force_receiver.initialize(self, player_config.force_config if player_config else null)

	var movement_config := (
		player_config.movement_config
		if player_config and player_config.movement_config
		else MovementConfig.new()
	)
	var envelope_provider := (
		Callable(health_system, "get_collision_envelope")
		if movement_config.hitbox_driven_collision
		else Callable()
	)
	collision_controller.initialize(self, movement_config, envelope_provider)
	_sync_pose_geometry()
	death_blood_effect = _create_subsystem(DEATH_BLOOD_EFFECT_SCRIPT.new(), "DeathBloodEffect") as DeathBloodEffect
	death_blood_effect.initialize(
		self,
		player_config.blood_effect_config if player_config else null,
		settings_service,
		Callable(health_system, "get_major_external_bleed_world_position")
		)

	# 命中反馈只消费医疗系统结果：伤口、喷溅、滴落与血泊不反向影响伤害判定。
	combat_effects = _create_subsystem(CombatEffects.new(), "CombatEffects")
	combat_effects.initialize(self)

	stamina_system.initialize(self, player_config.stamina_config if player_config else null)
	audio_controller.initialize(self, settings_service)

	weapon_feedback = _create_subsystem(PlayerWeaponFeedback.new(), "WeaponFeedback") as PlayerWeaponFeedback
	weapon_feedback.initialize(force_receiver, ik_rig, camera_controller, stamina_system, weapon_manager)


func _create_ui_subsystems() -> void:
	if is_ai_player:
		return
	screen_effects = _create_subsystem(PlayerScreenEffects.new(), "ScreenEffects")
	screen_effects.initialize(self, settings_service)
	add_to_group(NEAR_MISS_TARGET_GROUP)

	# 医疗治疗组件：节点名 "MedicalTreatment" 被 encounter_prototype 按路径读取，须留在玩家下。
	medical_treatment_component = _create_subsystem(preload("res://classes/encounter/medical_treatment_component.gd").new(), "MedicalTreatment") as MedicalTreatmentComponent
	medical_treatment_component.initialize(self)

	# UI 层：自己创建并持有 HUD / 设置 / 暂停 / 改装 / 控制台，并注册径向菜单轮盘。
	# 依赖显式注入；玩家核心只把产物引用回填到自己的字段上
	# （这些字段被 console_system、medical_debug_hud 等按名读取，必须保留）。
	ui_layer = _create_subsystem(PlayerUILayer.new(), "UILayer") as PlayerUILayer
	ui_layer.initialize(self, settings_service, weapon_manager, medical_treatment_component)
	settings_menu = ui_layer.settings_menu
	pause_menu = ui_layer.pause_menu
	weapon_mod_menu = ui_layer.weapon_mod_menu
	console_system = ui_layer.console_system
	radial_menu_service = ui_layer.radial_menu_service

	if OS.is_debug_build():
		free_camera_controller = _create_subsystem(FreeCameraController.new(), "FreeCameraController") as FreeCameraController


func _create_subsystem(subsystem: Node, node_name: String) -> Node:
	subsystem.name = node_name
	add_child(subsystem)
	return subsystem


func _connect_signals() -> void:
	control_state.control_changed.connect(_on_control_changed)
	model_manager.model_loaded.connect(_on_model_loaded)
	model_manager.model_unloaded.connect(turn_controller.cancel_turn_and_blend)
	if not is_ai_player:
		ragdoll_system.ragdoll_physics_started.connect(camera_controller.on_ragdoll_physics_started)
	weapon_manager.weapon_changed.connect(weapon_feedback.on_weapon_changed)
	weapon_manager.weapon_stats_changed.connect(weapon_feedback.sync_carry_weight_to_stamina)
	stance_controller.stance_changed.connect(movement_controller.apply_stance_value)
	stance_controller.stance_target_changed.connect(movement_controller.apply_stance_value)
	stance_controller.stance_changed.connect(camera_controller.apply_stance_value)
	stance_controller.stance_changed.connect(_sync_pose_geometry.unbind(1))
	stance_controller.prone_geometry_changed.connect(_sync_pose_geometry.unbind(1))
	stance_controller.prone_transition_changed.connect(_on_prone_transition_changed)
	collision_controller.transition_blocked.connect(stance_controller.reject_collision_transition)
	weapon_manager.aim_input_requested.connect(_request_aim)
	weapon_manager.weapon_fired.connect(_on_equipped_weapon_fired)
	movement_controller.started_sprinting.connect(weapon_manager.on_owner_started_sprinting)
	# 跳跃 → 即时扣除体力；持续消耗和恢复由体力系统读取实际移动状态。
	movement_controller.jumped.connect(stamina_system.on_jumped)
	stamina_system.became_exhausted.connect(movement_controller.on_stamina_exhausted)
	near_miss_received.connect(aim_tremor_controller.add_near_miss_pressure)
	died.connect(aim_tremor_controller.reset)
	revived.connect(aim_tremor_controller.reset)
	if screen_effects:
		near_miss_received.connect(screen_effects.add_suppression)
		health_system.damage_taken.connect(screen_effects._on_damage_taken)
		health_system.pain_changed.connect(screen_effects._on_pain_changed)
		died.connect(screen_effects.on_player_died)
	# 受击反馈：本期唯一接入点。力系统消费 damage_taken，
	# 姿态偏移由 ForceBodyModifier 叠加，冲量缓存供布娃娃消费。
	health_system.damage_taken.connect(force_receiver.apply_impact)
	_logger.debug("Player", "Signals have been connected. ")


func _on_model_loaded(model: Node3D) -> void:
	var weapon_mount := model_manager.find_node_by_names(["WeaponMount"], "Node3D") as Node3D
	ragdoll_system.initialize(
		model_manager.skeleton,
		model_manager.animator,
		model_manager.animation_tree,
		player_config.ragdoll_config if player_config else null,
		weapon_mount,
		not is_ai_player
	)

	# 模型朝向 +Z，角色默认朝向 -Z。
	model.rotation.y = PI
	_sync_pose_geometry()
	_activate_animation_and_controllers()
	_bind_skeleton_systems()
	if is_ai_player:
		model_manager.configure_world_visuals()
		camera_controller.bind_head_attachment()
	else:
		camera_controller.activate_model_camera()
	_setup_weapon_mount(weapon_mount, model)
	_equip_starting_weapon()
	if free_camera_controller:
		free_camera_controller.initialize(self, camera_controller)
	if is_ragdolled:
		_bind_ragdoll_camera()
		ragdoll_system.enable_deferred(PlayerRagdollSystem.DeathType.GENERIC, Vector3.ZERO,
			0.0, 0.0, MedicalEnums.DamageType.FALL, Vector3.ZERO, not is_alive)


func _activate_animation_and_controllers() -> void:
	if is_instance_valid(model_manager.animator):
		model_manager.animator.active = true
	if is_instance_valid(model_manager.animation_tree):
		model_manager.animation_tree.active = true
	animation_controller.initialize(self, movement_controller, model_manager, player_config)
	var spine_config := player_config.spine_aim_config if player_config else null
	var post_aim_pose := Callable()
	if lean_controller and is_instance_valid(model_manager.skeleton):
		if not spine_config:
			spine_config = SpineAimConfig.new()
		var ik_config := player_config.ik_config if player_config else null
		lean_controller.bind(model_manager.skeleton, self, spine_config, ik_config if ik_config else IKRigConfig.new())
		camera_controller.apply_lean_pose(0.0)
		post_aim_pose = _apply_lean_pose
	spine_aim_controller.setup(
		model_manager.skeleton,
		self,
		camera_controller,
		spine_config,
		post_aim_pose
	)


func _apply_lean_pose(skeleton: Skeleton3D, rotate_bone: Callable) -> void:
	lean_controller.apply_pose(skeleton, self, camera_controller.get_eye_position_for_head_pose, rotate_bone)
	camera_controller.apply_lean_pose(lean_controller.applied_angle, lean_controller.wall_limited, lean_controller.eye_world_position)


## 力系统在骨骼就绪后接管姿态叠加，并成为布娃娃的力提供者。
## IKRig 把自己的 modifier 排在这些姿态叠加之后，IK 拥有最终发言权。


func _bind_skeleton_systems() -> void:
	force_receiver.set_skeleton(model_manager.skeleton)
	_setup_force_modifier(model_manager.skeleton)
	ragdoll_system.set_force_provider(force_receiver)
	ik_rig.bind_skeleton(model_manager.skeleton)


## WeaponMount 提供动画姿态，IK 在独立的武器骨架上求解握把。
func _setup_weapon_mount(weapon_mount: Node3D, model: Node3D) -> void:
	if not weapon_mount:
		_logger.error("Player", "Cannot find any weapon mount,the weapon will be not visible.")
		_logger.error("Player", "If there's already a weapon mount,try to check if its name is \"WeaponMount\" ")
		return
	_logger.info("Player", "Weapon mount has been set: " + weapon_mount.name)
	var sway_pivot: Node3D = camera_controller.setup_weapon_sway_pivot(weapon_mount, model)
	if sway_pivot:
		weapon_manager.set_mount(sway_pivot)
		ragdoll_system.set_weapon_mount(camera_controller.get_weapon_pose_root())
		_logger.info("Player", "Weapon sway pivot created, weapons attach under: " + sway_pivot.name)
	else:
		weapon_manager.set_mount(weapon_mount)
		ragdoll_system.set_weapon_mount(weapon_mount)


## 装备配置里的初始武器；AI 走延迟加载，避免多 bot 同帧构建场景树。


func _equip_starting_weapon() -> void:
	# A model reload rebuilds the mount. Keep the dropped weapon for recovery.
	if weapon_drop_system.has_dropped_current_weapon():
		return
	if player_config and player_config.starting_weapon:
		_logger.debug("Player", "Initializing player's starting weapon...")
		if is_ai_player:
			_load_ai_starting_weapon.call_deferred(player_config.starting_weapon)
		else:
			weapon_manager.load_and_equip(player_config.starting_weapon)
	elif is_ai_player:
		_mark_ai_runtime_ready()


## 创建力姿态修饰器。IKRig 会把它排在 IK 之前，IK 在力偏移之上求解，
## 把被推开的双手拉回武器；摄像机不参与本期力系统。


func _setup_force_modifier(skeleton: Skeleton3D) -> void:
	if not is_instance_valid(skeleton) or not force_receiver:
		return
	var modifier := ForceBodyModifier.new()
	modifier.name = "ForceBodyModifier"
	skeleton.add_child(modifier)
	modifier.setup(force_receiver)


func _load_ai_starting_weapon(config: WeaponConfig) -> void:
	# Separate the weapon scene from the model scene, then let WeaponManager
	# spread default attachments over subsequent frames.
	await get_tree().process_frame
	await weapon_manager.load_and_equip_staggered(config)
	_mark_ai_runtime_ready()


func _mark_ai_runtime_ready() -> void:
	if _ai_runtime_ready:
		return
	_ai_runtime_ready = true
	ai_runtime_ready.emit()


# 输入与逐帧更新

func _process(delta: float) -> void:
	if weapon_manager.is_aiming and (not can_act_physically() or not (controllable or is_ai_player)):
		weapon_manager.cancel_aiming()
	var prone_transitioning := stance_controller.is_prone_transitioning()
	collision_controller.update_envelope_sampling(
		not prone_transitioning and not stance_controller.is_stance_transitioning()
	)
	var procedural_animation_active := is_alive and not is_ragdolled
	var prone := stance_controller.is_prone() or prone_transitioning
	if lean_controller:
		if procedural_animation_active and not prone:
			lean_controller.update(delta, _can_lean())
		else:
			lean_controller.reset()
			camera_controller.apply_lean_pose(0.0)
	if prone:
		model_manager.apply_stance_geometry(
			stance_controller.get_stance_value(), stance_controller.get_prone_geometry_blend()
		)
	# Prone clips own the spine and lower body, but the left hand must continue
	# following the weapon grip or the full-body clip lets it release the rifle.
	var sprint_pose := animation_controller.get_sprint_animation_weight()
	spine_aim_controller.process_aim(delta, procedural_animation_active and not prone, 1.0 - maxf(sprint_pose, 0.0))
	# The independent weapon rig still samples the authored hand pose when arm IK
	# is disabled, including the pre-physics death-animation phase.
	if not procedural_animation_active and not is_ragdolled:
		weapon_presentation_controller.ensure_pose_current(delta)
	ik_rig.update(delta, procedural_animation_active, prone, movement_controller.is_sprinting(), sprint_pose)


func _input(event: InputEvent) -> void:
	if not _can_use_local_input():
		return
	if lean_controller and _can_lean():
		lean_controller.handle_input(event)
	weapon_manager.handle_input(event)


func _can_use_local_input() -> bool:
	return not is_ai_player and can_act_physically() and controllable and not (ui_layer and ui_layer.is_capturing_input())


func _on_control_changed(enabled: bool) -> void:
	if not enabled and not is_ai_player:
		weapon_manager.cancel_held_input()


func _can_lean() -> bool:
	return _can_use_local_input() and not is_ragdolled \
		and not stance_controller.is_prone_or_transitioning() \
		and not movement_controller.is_sprinting()


func _request_aim(enabled: bool) -> void:
	if enabled and not _is_weapon_path_clear():
		return
	if enabled and movement_controller and movement_controller.is_sprinting():
		movement_controller.suppress_sprint_until_release()
	weapon_manager.set_aiming(enabled)


func _on_equipped_weapon_fired(_weapon: BaseWeapon) -> void:
	if not is_ai_player and movement_controller.is_sprinting() \
			and bool(settings_service.get_value("controls/fire_interrupts_sprint", false)):
		movement_controller.suppress_sprint_until_release()


func _on_prone_transition_changed(active: bool) -> void:
	collision_controller.on_prone_transition_changed(active, stance_controller.is_prone())
	_sync_pose_geometry()


func _sync_pose_geometry() -> void:
	if not player_config or not player_config.movement_config:
		return
	var stance := stance_controller.get_stance_value()
	var prone_blend := stance_controller.get_prone_geometry_blend()
	collision_controller.apply_stance_geometry(stance, prone_blend)
	model_manager.apply_stance_geometry(stance, prone_blend)


# 生命周期

## Medical action gate shared by local input, AI and interactions.
func can_act_physically() -> bool:
	return is_alive and not is_ragdolled \
		and (not health_system or not health_system.is_functionally_incapacitated())


func set_medical_incapacitation(incapacitated: bool, impact: DamageInfo = null) -> void:
	if not incapacitated:
		_restore_from_incapacitation()
	elif impact:
		var direction := impact.direction if impact.direction.is_finite() else Vector3.ZERO
		var mass := impact.impact_mass_kg if is_finite(impact.impact_mass_kg) else 0.0
		_enter_incapacitation(direction, impact.amount, mass, impact.type)
	else:
		_enter_incapacitation()


func set_medical_consciousness(conscious: bool) -> void:
	if is_alive:
		_medically_unconscious = not conscious
		if not conscious and look_controller:
			look_controller.cancel_incapacitated_look_motion()


## Rescue eligibility as presented by the patient. Dead and mobile players return NONE.
func get_rescue_status() -> RescueStatus:
	if not is_alive:
		return RescueStatus.NONE
	if _medically_unconscious:
		return RescueStatus.UNCONSCIOUS
	if has_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION):
		return RescueStatus.INCAPACITATED
	return RescueStatus.NONE


## A rescue interaction can suspend the patient's head look for the duration of a drag.
func set_rescue_dragged(dragged: bool) -> void:
	_rescue_dragged = dragged and get_rescue_status() != RescueStatus.NONE
	if _rescue_dragged and look_controller:
		look_controller.cancel_incapacitated_look_motion()


func can_look_while_incapacitated() -> bool:
	var camera := camera_controller.get_active_camera() if camera_controller else null
	return (
		not is_ai_player and get_rescue_status() == RescueStatus.INCAPACITATED
		and not _rescue_dragged and is_ragdolled
		and is_instance_valid(camera) and camera.current
		and control_state and control_state.is_controllable_ignoring(CONTROL_LOCK_MEDICAL_INCAPACITATION)
		and not (ui_layer and ui_layer.is_capturing_input())
		and Input.get_mouse_mode() == Input.MOUSE_MODE_CAPTURED and get_window().has_focus()
	)


func reset_medical_presentation() -> void:
	_medically_unconscious = false
	_rescue_dragged = false
	if look_controller:
		look_controller.reset_incapacitated_look()
	if screen_effects:
		screen_effects.reset_for_spawn()
	if audio_controller:
		audio_controller.reset_medical_audio()


# 生命周期

func go_unconscious(
	impact_direction: Vector3 = Vector3.ZERO,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET
) -> void:
	_enter_incapacitation(impact_direction, impact_energy_j, impact_mass_kg, impact_damage_type)
	set_medical_consciousness(false)


func _enter_incapacitation(
	impact_direction: Vector3 = Vector3.ZERO,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.FALL
) -> void:
	if not is_alive or has_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION):
		return
	var inherited_velocity := velocity
	weapon_drop_system.drop_current_weapon()
	acquire_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION)
	if weapon_mod_menu and weapon_mod_menu.is_open():
		weapon_mod_menu.close()
	if radial_menu_service and radial_menu_service.is_open():
		radial_menu_service.close(false)
	# 停止动画控制器的状态机，防止 AnimationTree 每帧覆盖物理骨骼姿势导致穿地
	animation_controller.on_unconscious()
	_activate_ragdoll(
		PlayerRagdollSystem.DeathType.GENERIC, impact_direction,
		impact_energy_j, impact_mass_kg, impact_damage_type, inherited_velocity, false
	)


func regain_consciousness() -> void:
	_restore_from_incapacitation()
	set_medical_consciousness(true)


func _restore_from_incapacitation() -> void:
	if not is_alive or not has_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION):
		return
	if health_system and health_system.is_functionally_incapacitated():
		return
	_rescue_dragged = false
	_restore_body_from_ragdoll()
	_clear_forces_for_spawn()
	animation_controller.resume_locomotion()
	if not is_ai_player:
		camera_controller.enable_camera()
	collision_controller.set_body_collision_enabled(true)
	weapon_drop_system.restore_current_weapon()
	release_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION)


func die(
	death_type: PlayerRagdollSystem.DeathType = PlayerRagdollSystem.DeathType.GENERIC,
	impact_direction: Vector3 = Vector3.ZERO,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET
) -> void:
	if not is_alive:
		return
	var inherited_velocity := velocity
	is_alive = false
	_rescue_dragged = false
	# Recoil and hit pose state must not leak into the ragdoll lifecycle. The
	# pending impact impulse is kept separately for PlayerRagdollSystem.
	if force_receiver:
		force_receiver.clear_recoil_state()
	_activate_ragdoll(
		death_type, impact_direction,
		impact_energy_j, impact_mass_kg, impact_damage_type, inherited_velocity
	)
	_logger.info("Player", "Player " + get_parent().name + "has died. (type: %d)" % death_type)


## Shared activation for incapacitation and death.
func _activate_ragdoll(
	death_type: PlayerRagdollSystem.DeathType,
	impact_direction: Vector3,
	impact_energy_j: float = 0.0,
	impact_mass_kg: float = 0.0,
	impact_damage_type: MedicalEnums.DamageType = MedicalEnums.DamageType.BULLET,
	inherited_velocity: Vector3 = Vector3.ZERO,
	play_death_animation: bool = true
) -> void:
	if is_ragdolled:
		return
	if free_camera_controller:
		free_camera_controller.force_exit()
	if camera_controller:
		camera_controller.clear_pain_impulse()
		camera_controller.set_ragdoll_camera_shake(false)
		camera_controller.reset_weapon_pose_to_hip()
	is_ragdolled = true
	spine_aim_controller.process_aim(0.0, false)
	ik_rig.update(0.0, false, false, false)
	velocity = Vector3.ZERO
	clear_ai_motion()
	clear_ai_input()
	movement_controller.clear_test_motion()
	clear_ai_player_test_fire()
	weapon_manager.cancel_held_input()
	if is_instance_valid(weapon_manager.current_weapon):
		weapon_manager.current_weapon.interrupt_reload()
	collision_controller.set_body_collision_enabled(false)
	# 轻微上移玩家原点，给物理骨骼初始位置留出与地面的间隙，
	# 防止 Jolt 检测到初始穿插后将骨骼向下弹出
	global_position.y += 0.05
	_bind_ragdoll_camera()
	ragdoll_system.enable_deferred(
		death_type, impact_direction,
		impact_energy_j, impact_mass_kg, impact_damage_type, inherited_velocity, play_death_animation
	)


func _bind_ragdoll_camera() -> void:
	if not is_ai_player and camera_controller:
		camera_controller.disable_camera(model_manager.skeleton)
		camera_controller.set_ragdoll_camera_shake(true)



func _bind_ragdoll_camera() -> void:
	if not is_ai_player and camera_controller:
		camera_controller.disable_camera(model_manager.skeleton)
		camera_controller.set_ragdoll_camera_shake(true)


func revive() -> void:
	if is_alive:
		return

	# revived 的监听者需要已恢复的碰撞和动画。
	_restore_body_from_ragdoll()
	velocity = Vector3.ZERO
	if not is_ai_player:
		camera_controller.enable_camera()
	collision_controller.set_body_collision_enabled(true)
	release_control_lock(CONTROL_LOCK_MEDICAL_INCAPACITATION)
	_clear_forces_for_spawn()
	is_alive = true

	_logger.info("Player", "Player " + get_parent().name + "has revived.")


func _restore_body_from_ragdoll() -> void:
	var position_before_restore := global_position
	ragdoll_system.disable()
	is_ragdolled = false
	global_position = position_before_restore


func _clear_forces_for_spawn() -> void:
	if force_receiver:
		force_receiver.clear_forces()
		force_receiver.clear_pending_impulse()


## 初始化遭遇战出生状态，清理死亡、昏迷、布娃娃和控制锁残留。
func prepare_for_encounter_spawn(spawn_transform: Transform3D) -> void:
	if not is_alive:
		revive()
	elif health_system:
		health_system.reset_for_spawn()
		_near_miss_epoch += 1
		aim_tremor_controller.reset()

	_restore_from_incapacitation()
	if is_ragdolled:
		_restore_body_from_ragdoll()
		animation_controller.resume_locomotion()
	_clear_forces_for_spawn()
	velocity = Vector3.ZERO
	clear_ai_motion()
	clear_ai_input()
	if movement_controller:
		movement_controller.clear_locomotion_state()
	collision_controller.set_body_collision_enabled(true)

	_controllable_fallback = true
	if control_state:
		control_state.reset_for_spawn()
	else:
		controllable = true
	if not is_ai_player:
		request_mouse_mode(MOUSE_OWNER_CAMERA, Input.MOUSE_MODE_CAPTURED, 0)
		if camera_controller:
			camera_controller.enable_camera()
	global_transform = spawn_transform


func set_controllable(enabled: bool) -> void:
	controllable = enabled
	_logger.info("Player", "Controller of player " + get_parent().name + " has been" + ("ENABLED" if enabled else "DISABLED"))

# AI 输入接口

## Debug-only Bot motion bridge. The actual movement remains in the normal
## CharacterBody3D movement controller and is therefore visible to ragdoll.
func set_ai_player_test_motion(world_velocity: Vector3) -> bool:
	if not is_ai_player or not movement_controller or not can_act_physically():
		return false
	movement_controller.set_test_motion_velocity(world_velocity)
	return true

func stop_ai_player_test_motion() -> bool:
	if not is_ai_player or not movement_controller:
		return false
	movement_controller.clear_test_motion()
	return true

func is_bot_test_motion_active() -> bool:
	return is_ai_player and movement_controller and movement_controller.is_test_motion_active()


## Runtime AI movement bridge. This is separate from the console-only test
## motion bridge, while still using the normal CharacterBody3D movement path.
func set_ai_motion(world_velocity: Vector3) -> bool:
	if not is_ai_player or not movement_controller or not can_act_physically():
		return false
	movement_controller.set_ai_motion_velocity(world_velocity)
	return true


## Runtime AI virtual input. Movement is calculated by the same locomotion
## path used by the player, including stance, stamina, injury and acceleration.
func set_ai_input(world_direction: Vector3, sprinting: bool = false) -> bool:
	if not is_ai_player or not movement_controller or not can_act_physically():
		return false
	movement_controller.set_ai_input(world_direction, sprinting)
	return true


func clear_ai_input() -> void:
	if movement_controller:
		movement_controller.clear_ai_input()


## Virtual mouse input. PlayerTurnController owns body yaw, including turn clips.
func set_ai_aim_direction(world_direction: Vector3, delta: float = 1.0 / 60.0, speed_degrees: float = 150.0) -> bool:
	if not is_ai_player or not can_act_physically() or not look_controller:
		return false
	if not world_direction.is_finite() or world_direction.is_zero_approx():
		return false
	var direction := world_direction.normalized()
	var horizontal := Vector3(direction.x, 0.0, direction.z)
	var yaw := look_controller.get_base_yaw()
	if horizontal.length_squared() > 0.000001:
		var local_direction := global_basis.orthonormalized().inverse() * horizontal
		yaw = rotation.y + atan2(-local_direction.x, -local_direction.z)
	var pitch := atan2(direction.y, horizontal.length())
	look_controller.steer_ai_view(yaw, pitch, deg_to_rad(clampf(speed_degrees, 1.0, 180.0)) * maxf(delta, 0.0))
	return true


func set_ai_fire_input(pressed: bool) -> void:
	if not is_ai_player or not weapon_manager:
		return
	if _ai_test_fire_override != -1:
		return
	if pressed and not can_act_physically():
		return
	_apply_ai_fire_input(pressed)


## Debug-only trigger override used by console commands. "auto" returns
## ownership to the tactical brain; the other actions keep it overridden.
func set_ai_player_test_fire(action: String) -> bool:
	if not is_ai_player or not can_act_physically() or not weapon_manager \
			or not weapon_manager.current_weapon:
		return false
	match action.to_lower():
		"press":
			if _ai_test_fire_override != 1:
				_apply_ai_fire_input(false)
			_ai_test_fire_override = 1
			_apply_ai_fire_input(true)
		"release":
			_ai_test_fire_override = 0
			_apply_ai_fire_input(false)
		"tap":
			_ai_test_fire_override = 0
			_apply_ai_fire_input(false)
			_apply_ai_fire_input(true)
			_finish_ai_test_fire_tap.call_deferred()
		"auto":
			_apply_ai_fire_input(false)
			_ai_test_fire_override = -1
		_:
			return false
	return true


func clear_ai_player_test_fire() -> void:
	if weapon_manager:
		weapon_manager.release_trigger()
	_ai_test_fire_override = -1


func _finish_ai_test_fire_tap() -> void:
	if _ai_test_fire_override == 0:
		_apply_ai_fire_input(false)


func _apply_ai_fire_input(pressed: bool) -> void:
	if pressed:
		weapon_manager.press_trigger()
	else:
		weapon_manager.release_trigger()


## AIPlayer 姿态输入，复用与玩家 C 键/滚轮相同的 StanceController。
func set_ai_stance(crouching: bool) -> bool:
	if not is_ai_player or not stance_controller or not can_act_physically():
		return false
	stance_controller.transition_to_stance(1.0 if crouching else 0.0)
	return true


func clear_ai_motion() -> void:
	if movement_controller:
		movement_controller.clear_ai_motion()


# 控制权接口

## 由需要临时接管输入的组件持有独立锁，避免互相覆盖控制状态。
func acquire_control_lock(owner: String) -> void:
	if control_state:
		control_state.acquire_lock(owner)


## 释放指定组件的输入锁，不影响其他锁或玩家生命周期状态。
func release_control_lock(owner: String) -> void:
	if control_state:
		control_state.release_lock(owner)


func has_control_lock(owner: String) -> bool:
	return control_state.has_lock(owner) if control_state else false


func request_mouse_mode(owner: String, mode: int, priority: int = 0) -> void:
	if control_state:
		control_state.request_mouse_mode(owner, mode, priority)


func release_mouse_mode(owner: String) -> void:
	if control_state:
		control_state.release_mouse_mode(owner)


# Mod热重载
func reload_model() -> void:
	if player_config and player_config.model_scene:
		model_manager.load_model(player_config)

## Distribute one weapon recoil wrench over the active stock and hand contacts.
func apply_weapon_recoil(weapon: BaseWeapon, recoil_data: Dictionary) -> void:
	if not is_ragdolled:
		weapon_feedback.apply_recoil(weapon, recoil_data)


func debug_refill_ammo() -> void:
	if weapon_manager:
		weapon_manager.debug_refill_ammo()


# 组件状态提供者

func _get_weapon_probe_origin() -> Vector3:
	var camera := camera_controller.get_active_camera()
	return camera_controller.get_weapon_view_transform().origin if is_instance_valid(camera) else global_position + Vector3.UP * 1.6


func _get_weapon_probe_muzzle() -> Dictionary:
	var weapon := weapon_manager.current_weapon
	if not is_instance_valid(weapon) or is_ragdolled:
		return {}
	var length := weapon.config.weapon_length if weapon.config else 0.7
	if weapon.attachment_manager:
		length += weapon.attachment_manager.get_total_length_modifier()
	var muzzle := weapon.get_muzzle_transform()
	return {"position": muzzle.origin, "direction": -muzzle.basis.z.normalized(), "length": length}


func _can_fire_weapon() -> bool:
	return can_act_physically() and _is_weapon_path_clear()


func _is_weapon_path_clear() -> bool:
	if not is_instance_valid(weapon_presentation_controller) or not is_instance_valid(weapon_obstruction_detector):
		return true
	var threshold := weapon_presentation_controller.get_obstruction_fire_threshold()
	return maxf(weapon_obstruction_detector.get_obstruction_weight(),
		weapon_presentation_controller.get_obstruction_weight()) < threshold


func _on_weapon_obstruction_changed(weight: float) -> void:
	weapon_presentation_controller.set_obstruction_target(weight)
	if not is_ai_player and weapon_manager.is_aiming and not _is_weapon_path_clear():
		weapon_manager.cancel_aiming()


func _get_weapon_presentation_state() -> Dictionary:
	var camera := camera_controller.get_active_camera()
	var view := camera_controller.get_weapon_view_transform() if is_instance_valid(camera) else Transform3D(
		Basis.from_euler(Vector3(camera_controller.get_vertical_angle(), camera_controller.get_view_yaw(), 0.0)),
		camera_controller.get_ai_eye_position() if is_ai_player else global_position)
	var ads_blend := camera_controller.get_ads_blend()
	return {
		"active": not is_ragdolled,
		"view": view,
		"ads_blend": ads_blend,
		"hip_alignment_allowed": is_alive and is_instance_valid(camera) \
			and not movement_controller.is_sprinting() and not movement_controller.is_prone_rolling(),
		"ads_breath_pose": aim_breathing_controller.get_breath_pose(),
		"ads_tremor_pose": aim_tremor_controller.get_tremor_pose(ads_blend) if is_alive else Transform3D.IDENTITY,
		"local_velocity": global_basis.orthonormalized().inverse() * velocity,
		"stability": health_system.get_aim_stability_multiplier() if health_system else 1.0,
	}


func _get_aim_breathing_state() -> Dictionary:
	var aiming := weapon_manager.is_aiming and is_alive and not is_ragdolled and controllable
	return {
		"aiming": aiming,
		"hold_requested": _can_use_local_input() and Input.is_action_pressed("hold_breath"),
	}
