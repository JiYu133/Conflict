extends Node

var _api: DebugAPI


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	_api = DebugAPI.new(get_tree())
	var weapon := BaseWeapon.new()
	var slot := AttachmentSlot.new()
	slot.name = "MagazineWell"
	slot.slot_type = AttachmentSlot.SlotType.MAGAZINE_WELL
	weapon.add_child(slot)
	var config := WeaponConfig.new()
	config.logic_enabled = true
	weapon.initialize(config)
	add_child(weapon)

	var magazine := MagazineConfig.new()
	magazine.attachment_type = AttachmentConfig.AttachmentType.MAGAZINE
	magazine.no_visual = true
	magazine.stage_mag_out_time = 0.10
	magazine.stage_mag_in_time = 0.30
	_api.assert_equal(weapon.equip_attachment("MagazineWell", magazine), true, "magazine_equipped")
	weapon.debug_set_ammo_state(2, 30)

	var started_stages: Array[int] = []
	var finished_stages: Array[int] = []
	var checkpoints: Array = []
	var countdowns: Array[float] = []
	var completions: Array[bool] = []
	weapon.reload_stage_started.connect(func(stage: int, _duration: float): started_stages.append(stage))
	weapon.reload_stage_finished.connect(func(stage: int): finished_stages.append(stage))
	weapon.reload_interrupted.connect(func(stages: Array): checkpoints.append(stages))
	weapon.reload_countdown_started.connect(func(duration: float): countdowns.append(duration))
	weapon.reload_finished.connect(func(): completions.append(weapon.is_reloading))

	weapon.reload()
	var first_stage: int = await weapon.reload_stage_finished
	_api.assert_equal(first_stage, BaseWeapon.ReloadStage.MAG_OUT, "first_stage_completed")
	await get_tree().create_timer(0.10).timeout
	weapon.interrupt_reload()
	weapon.reload()
	_api.assert_equal(checkpoints, [[BaseWeapon.ReloadStage.MAG_OUT]], "checkpoint_keeps_completed_stage")
	_api.assert_equal(started_stages.duplicate(), [BaseWeapon.ReloadStage.MAG_OUT, BaseWeapon.ReloadStage.MAG_IN,
		BaseWeapon.ReloadStage.MAG_IN], "retry_only_restarts_interrupted_stage")
	_api.assert_equal(is_equal_approx(countdowns.back(), magazine.stage_mag_in_time), true, "retry_countdown")

	# The original MAG_IN timer expires before the retried stage.
	await get_tree().create_timer(0.24).timeout
	_api.assert_equal(weapon.is_reloading, true, "old_timer_cannot_finish_retry")
	_api.assert_equal(weapon.get_current_magazine_count(), 2, "old_timer_cannot_swap_magazines")
	_api.assert_equal(finished_stages.duplicate(), [BaseWeapon.ReloadStage.MAG_OUT], "old_timer_emits_no_stage_signal")

	await get_tree().create_timer(0.20).timeout
	_api.assert_equal(finished_stages.duplicate(), [BaseWeapon.ReloadStage.MAG_OUT, BaseWeapon.ReloadStage.MAG_IN],
		"each_stage_finishes_once")
	_api.assert_equal(completions.duplicate(), [false], "weapon_finishes_once_after_clearing_active_state")
	_api.assert_equal(weapon.get_current_magazine_count(), 30, "reload_swaps_magazine")
	_api.assert_equal(weapon.has_chambered_round(), true, "tactical_reload_preserves_chamber")

	magazine.stage_mag_out_time = 0.0
	magazine.stage_mag_in_time = 0.0
	magazine.stage_charge_time = 0.0
	magazine.reload_empty_time = 0.10
	weapon.debug_set_ammo_state(0, 30, false)
	await weapon.reload()
	_api.assert_equal(finished_stages.back(), BaseWeapon.ReloadStage.WHOLE, "unconfigured_stages_use_whole_reload")
	_api.assert_equal(weapon.has_chambered_round(), true, "empty_reload_chambers_round")
	_api.assert_equal(weapon.get_current_magazine_count(), 29, "empty_reload_chamber_accounts_for_round")

	var report := _api.get_assertion_report()
	print(JSON.stringify(report))
	get_tree().quit(0 if report.get("ok", false) else 1)
