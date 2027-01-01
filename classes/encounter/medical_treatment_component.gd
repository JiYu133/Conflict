class_name MedicalTreatmentComponent
extends Node

const OPTION_SCRIPT := preload("res://classes/ui/radial_menu_option.gd")
const DRAG_START_RANGE := 1.8
const DRAG_RELEASE_RANGE := 3.1
const DRAG_SLACK := 0.95
const DRAG_MAX_SPEED := 3.2
const DRAG_MAX_ACCELERATION := 25.0
const DRAG_BLOCKED_SECONDS := 0.75
const TREATMENTS := [
	MedicalEnums.TreatmentType.TOURNIQUET,
	MedicalEnums.TreatmentType.WOUND_PACKING,
	MedicalEnums.TreatmentType.CHEST_SEAL,
	MedicalEnums.TreatmentType.BANDAGE,
	MedicalEnums.TreatmentType.SPLINT,
	MedicalEnums.TreatmentType.MORPHINE,
]

var player: BasePlayer
var config: EncounterConfig
var inventory: Dictionary = {}
var active := false
var active_target: BasePlayer
var active_treatment: int = -1
var active_time := 0.0
var _claimed_casualty: BasePlayer
var _drag_target: WeakRef
var _blocked_time := 0.0

signal treatment_started(target: BasePlayer, treatment: int)
signal treatment_interrupted(target: BasePlayer, treatment: int, reason: StringName)
signal treatment_completed(target: BasePlayer, treatment: int)
signal treatment_finished(target: BasePlayer, treatment: int, success: bool)

func initialize(actor: BasePlayer, encounter_config: EncounterConfig = null) -> void:
	_interrupt(&"reinitialized")
	release_casualty(true)
	player = actor
	config = encounter_config if encounter_config else EncounterConfig.new()
	inventory = {
		MedicalEnums.TreatmentType.BANDAGE: config.bandage_count,
		MedicalEnums.TreatmentType.TOURNIQUET: config.tourniquet_count,
		MedicalEnums.TreatmentType.CHEST_SEAL: config.chest_seal_count,
		MedicalEnums.TreatmentType.WOUND_PACKING: config.wound_packing_count,
		MedicalEnums.TreatmentType.SPLINT: config.splint_count,
		MedicalEnums.TreatmentType.MORPHINE: config.morphine_count,
	}

func get_wheel_options() -> Array[RadialMenuOption]:
	var options: Array[RadialMenuOption] = []
	var target := _find_target()
	var target_ref: WeakRef = weakref(target) if target else null
	var drag_option := OPTION_SCRIPT.new() as RadialMenuOption
	if get_drag_target():
		drag_option.id = "release_drag"
		drag_option.title = "松开伤员"
		drag_option.execute = release_drag
		options.append(drag_option)
	elif can_start_drag(target):
		drag_option.id = "drag_casualty"
		drag_option.title = "拖拽伤员"
		drag_option.execute = func(): begin_drag(target_ref.get_ref() as BasePlayer)
		options.append(drag_option)
	for treatment in [
		MedicalEnums.TreatmentType.BANDAGE,
		MedicalEnums.TreatmentType.TOURNIQUET,
		MedicalEnums.TreatmentType.CHEST_SEAL,
		MedicalEnums.TreatmentType.WOUND_PACKING,
		MedicalEnums.TreatmentType.SPLINT,
		MedicalEnums.TreatmentType.MORPHINE,
	]:
		var option := OPTION_SCRIPT.new() as RadialMenuOption
		option.id = str(treatment)
		option.title = _display_name(treatment)
		option.description = "剩余 %d" % int(inventory.get(treatment, 0))
		option.is_enabled = can_start_treatment_on(target, treatment)
		option.disabled_reason = "当前目标不适用" if not option.is_enabled else ""
		option.execute = func(): begin_treatment_on(target_ref.get_ref() as BasePlayer if target_ref else null, treatment)
		options.append(option)
	return options

func can_start_treatment(treatment: int) -> bool:
	return can_start_treatment_on(_find_target(), treatment)


func can_start_treatment_on(target: BasePlayer, treatment: int) -> bool:
	if active or get_drag_target() or not _can_act():
		return false
	if is_instance_valid(_claimed_casualty) and _claimed_casualty != target and can_rescue(_claimed_casualty):
		return false
	if int(inventory.get(treatment, 0)) <= 0:
		return false
	return _allowed_target(treatment, target) and _find_treatment_part(target, treatment) >= 0


## Checks bleeding and breathing treatments before fracture and pain relief.
func get_available_first_aid(target: BasePlayer) -> int:
	for treatment in TREATMENTS:
		if get_inventory(treatment) > 0 and _find_treatment_part(target, treatment) >= 0:
			return treatment
	return -1

func begin_treatment(treatment: int) -> bool:
	return begin_treatment_on(_find_target(), treatment)


func begin_treatment_on(target: BasePlayer, treatment: int) -> bool:
	if not can_start_treatment_on(target, treatment):
		return false
	if target != player and target.is_ragdolled and not claim_casualty(target):
		return false
	if target == _claimed_casualty:
		target.ragdoll_system.set_active_rescue_stage(player, PlayerRagdollSystem.RescueStage.TREATING)
	active_target = target
	active_treatment = treatment
	active_time = 0.0
	active = true
	player.acquire_control_lock(BasePlayer.CONTROL_LOCK_MEDICAL)
	_set_weapon_restricted(true)
	treatment_started.emit(target, treatment)
	if active and is_instance_valid(target) and target.health_system:
		target.health_system.notify_treatment_started(target, treatment)
	return true

func cancel_treatment(reason: StringName = &"cancelled") -> void:
	_interrupt(reason)

func get_inventory(treatment: int) -> int:
	return int(inventory.get(treatment, 0))

static func can_treat_self(treatment: int) -> bool:
	return treatment != MedicalEnums.TreatmentType.WOUND_PACKING


## World position for scene rules and navigation. The pelvis follows physics even
## when the disabled character capsule is still at the incapacitation point.
static func get_casualty_world_position(casualty: BasePlayer) -> Vector3:
	var anchor := casualty.ragdoll_system.get_rescue_anchor() if casualty.ragdoll_system else null
	return anchor.global_position if anchor else casualty.global_position


## Null if there is no ground contact within the probe range. Query on a physics tick.
static func get_casualty_ground_position(casualty: BasePlayer) -> Variant:
	if not is_instance_valid(casualty) or not casualty.ragdoll_system:
		return null
	return casualty.ragdoll_system.get_rescue_ground_hit().get("position")


static func get_drag_rescuer(casualty: BasePlayer) -> BasePlayer:
	if is_instance_valid(casualty) and casualty.ragdoll_system:
		return casualty.ragdoll_system.get_drag_rescuer()
	return null


## Returns the current living drag rescuer if their character body overlaps the area.
static func get_overlapping_drag_rescuer(casualty: BasePlayer, zone: Area3D) -> BasePlayer:
	var rescuer := get_drag_rescuer(casualty)
	if rescuer and is_instance_valid(zone) and zone.is_inside_tree() and zone.monitoring and zone.overlaps_body(rescuer):
		return rescuer
	return null


func get_drag_target() -> BasePlayer:
	var target := _drag_target.get_ref() as BasePlayer if _drag_target else null
	return target if target and get_drag_rescuer(target) == player else null


func can_rescue(target: BasePlayer) -> bool:
	if not _can_act() or not _is_live_actor(target) or target == player or target.faction != player.faction:
		return false
	if not target.is_ragdolled or not target.ragdoll_system or not target.ragdoll_system.get_rescue_anchor():
		return false
	var rescuer := target.ragdoll_system.get_rescue_owner()
	return not rescuer or rescuer == player


func claim_casualty(target: BasePlayer) -> bool:
	if not can_rescue(target):
		return false
	if _claimed_casualty == target:
		return target.ragdoll_system.claim_rescue(player)
	if active or get_drag_target() or (is_instance_valid(_claimed_casualty) \
			and _claimed_casualty.ragdoll_system \
			and _claimed_casualty.ragdoll_system.get_rescue_owner() == player):
		return false
	if not target.ragdoll_system.claim_rescue(player):
		return false
	_claimed_casualty = target
	return true


func release_casualty(interrupted := true) -> void:
	if active and is_instance_valid(_claimed_casualty) and active_target == _claimed_casualty:
		return
	if is_instance_valid(_claimed_casualty) and _claimed_casualty.ragdoll_system:
		_claimed_casualty.ragdoll_system.release_rescue(player, interrupted)
	_claimed_casualty = null
	_drag_target = null
	_blocked_time = 0.0
	if not active:
		_set_weapon_restricted(false)


func can_start_drag(target: BasePlayer) -> bool:
	if active or get_drag_target() or not can_rescue(target):
		return false
	var position := get_casualty_world_position(target)
	return player.global_position.distance_to(position) <= DRAG_START_RANGE and _has_clear_reach(position)


func begin_drag(target: BasePlayer) -> bool:
	if not can_start_drag(target) or not claim_casualty(target):
		return false
	target.ragdoll_system.set_active_rescue_stage(player, PlayerRagdollSystem.RescueStage.DRAGGING)
	_drag_target = weakref(target)
	_blocked_time = 0.0
	_set_weapon_restricted(true)
	return true


func release_drag(interrupted := true) -> void:
	release_casualty(interrupted)


func _physics_process(delta: float) -> void:
	if _drag_target:
		_update_drag(delta)
	elif not active and is_instance_valid(_claimed_casualty) and not can_rescue(_claimed_casualty):
		release_casualty()
	if not active:
		return
	if not _can_act() or not is_instance_valid(active_target) or not _is_live_actor(active_target) \
			or not player.has_control_lock(BasePlayer.CONTROL_LOCK_MEDICAL):
		_interrupt(&"target_or_actor_invalid")
		return
	if active_target.is_ragdolled and active_target != _claimed_casualty:
		_interrupt(&"target_became_casualty")
		return
	if player.global_position.distance_to(get_casualty_world_position(active_target)) > config.max_medical_distance:
		_interrupt(&"distance_exceeded")
		return
	if not _allowed_target(active_treatment, active_target):
		_interrupt(&"target_out_of_reach")
		return
	active_time += delta
	if active_time < config.treatment_duration:
		return
	var part := _find_treatment_part(active_target, active_treatment)
	var success := part >= 0 and active_target.health_system.apply_treatment(active_treatment, part)
	if success:
		inventory[active_treatment] = int(inventory[active_treatment]) - 1
		_complete()
	else:
		_interrupt(&"no_longer_applicable")


func _update_drag(delta: float) -> void:
	var target := get_drag_target()
	if not target:
		release_drag()
		return
	var ragdoll := target.ragdoll_system
	var anchor := ragdoll.get_rescue_anchor()
	var offset := player.global_position - anchor.global_position
	if offset.length_squared() > DRAG_RELEASE_RANGE * DRAG_RELEASE_RANGE:
		release_drag()
		return
	var horizontal := offset.slide(Vector3.UP)
	var distance := horizontal.length()
	var direction := horizontal.normalized()
	var obstructed := not _has_clear_reach(anchor.global_position)
	var taut := distance > DRAG_START_RANGE or absf(offset.y) > DRAG_START_RANGE
	if obstructed or (taut and anchor.linear_velocity.dot(direction) < 0.18):
		_blocked_time += delta
		if _blocked_time >= DRAG_BLOCKED_SECONDS:
			release_drag()
			return
	else:
		_blocked_time = 0.0
	if obstructed or distance <= DRAG_SLACK:
		return
	var desired_speed := minf((distance - DRAG_SLACK) * 5.0, DRAG_MAX_SPEED)
	ragdoll.pull_rescue_anchor(player, direction, desired_speed, DRAG_MAX_ACCELERATION, delta)


func _set_weapon_restricted(restricted: bool) -> void:
	if is_instance_valid(player) and player.weapon_manager:
		player.weapon_manager.set_medical_action_active(restricted)


func _can_act() -> bool:
	return is_instance_valid(player) and _is_live_actor(player) and player.can_act_physically()


func _is_live_actor(actor: BasePlayer) -> bool:
	return is_instance_valid(actor) and actor.is_inside_tree() and not actor.is_queued_for_deletion() and actor.is_alive


func _has_clear_reach(position: Vector3) -> bool:
	var ray := PhysicsRayQueryParameters3D.create(player.global_position, position, PhysicsLayers.WORLD)
	return player.get_world_3d().direct_space_state.intersect_ray(ray).is_empty()


func _interrupt(reason: StringName) -> void:
	if not active:
		return
	var target := active_target if is_instance_valid(active_target) else null
	var treatment := active_treatment
	active = false
	active_target = null
	active_treatment = -1
	active_time = 0.0
	if is_instance_valid(player):
		player.release_control_lock(BasePlayer.CONTROL_LOCK_MEDICAL)
	release_casualty(true)
	treatment_interrupted.emit(target, treatment, reason)
	if is_instance_valid(target) and target.health_system:
		target.health_system.notify_treatment_interrupted(target, treatment, reason)
	treatment_finished.emit(target, treatment, false)

func _complete() -> void:
	if not active:
		return
	var target := active_target
	var treatment := active_treatment
	active = false
	active_target = null
	active_treatment = -1
	active_time = 0.0
	if is_instance_valid(player):
		player.release_control_lock(BasePlayer.CONTROL_LOCK_MEDICAL)
	release_casualty(false)
	treatment_completed.emit(target, treatment)
	if is_instance_valid(target) and target.health_system:
		target.health_system.notify_treatment_completed(target, treatment)
	treatment_finished.emit(target, treatment, true)

func _exit_tree() -> void:
	_interrupt(&"component_removed")
	release_casualty()

func _find_target() -> BasePlayer:
	if not _can_act():
		return null
	var camera := player.get_viewport().get_camera_3d()
	if camera:
		var query := PhysicsRayQueryParameters3D.create(
			camera.global_position,
			camera.global_position - camera.global_basis.z * config.max_medical_distance,
			PhysicsLayers.BALLISTIC_TARGETS
		)
		var exclusions: Array[RID] = [player.get_rid()]
		if player.health_system:
			exclusions.append_array(player.health_system.get_hitbox_rids())
		query.exclude = exclusions
		var hit := player.get_world_3d().direct_space_state.intersect_ray(query)
		var collider := hit.get("collider") as Node
		while collider:
			if collider is BasePlayer:
				return collider as BasePlayer
			collider = collider.get_parent()
	return player

func _allowed_target(treatment: int, target: BasePlayer) -> bool:
	if not _is_live_actor(target):
		return false
	if target == player:
		return can_treat_self(treatment)
	if target.faction != player.faction:
		return false
	if target.is_ragdolled and not can_rescue(target):
		return false
	var position := get_casualty_world_position(target)
	return player.global_position.distance_to(position) <= config.max_medical_distance and _has_clear_reach(position)

func _find_treatment_part(target: BasePlayer, treatment: int) -> int:
	if not _is_live_actor(target) or not target.health_system or not target.health_system.vitals:
		return -1
	return target.health_system.get_first_treatable_part(treatment)

func _display_name(treatment: int) -> String:
	if treatment == MedicalEnums.TreatmentType.WOUND_PACKING:
		return "Wound packing"
	match treatment:
		MedicalEnums.TreatmentType.BANDAGE: return "绷带"
		MedicalEnums.TreatmentType.TOURNIQUET: return "止血带"
		MedicalEnums.TreatmentType.CHEST_SEAL: return "胸封"
		MedicalEnums.TreatmentType.SPLINT: return "夹板"
		MedicalEnums.TreatmentType.MORPHINE: return "吗啡"
	return "医疗"
