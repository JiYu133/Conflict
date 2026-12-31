extends Node3D

var _failures := 0


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	var manager := WeaponManager.new()
	add_child(manager)
	manager.set_mount(self)
	var weapon := BaseWeapon.new()
	weapon.add_child(_slot("Cover", AttachmentSlot.SlotType.RECEIVER_COVER))
	weapon.add_child(_slot("Magazine", AttachmentSlot.SlotType.MAGAZINE_WELL))
	weapon.initialize(WeaponConfig.new())
	manager.equip_weapon(weapon)

	var cover := _cover_config("Cover A")
	var alternate_cover := _cover_config("Cover B")
	var magazine := _magazine_config(10)
	var alternate_magazine := _magazine_config(20)
	var optic := AttachmentConfig.new()
	optic.attachment_type = AttachmentConfig.AttachmentType.OPTIC
	optic.no_visual = true
	optic.rail_adjustable = true
	optic.rail_offset_max = 1.0
	var original := {"Cover": cover, "Magazine": magazine, "Optic": optic}
	var attachments := weapon.attachment_manager
	_check(manager.apply_attachment_loadout(weapon, original, {"Optic": 0.25}).is_empty(), "valid nested loadout applies")
	weapon.debug_set_ammo_state(3, 5)
	var previous_cover := attachments.get_attachment_in_slot("Cover")
	var previous_magazine := attachments.get_attachment_in_slot("Magazine")
	var previous_optic := attachments.get_attachment_in_slot("Optic")
	var updates := {"count": 0}
	manager.weapon_stats_changed.connect(func(): updates.count += 1)

	var invalid_optic := optic.duplicate() as AttachmentConfig
	invalid_optic.required_slots = [AttachmentSlot.SlotType.STOCK_ADAPTER]
	var changed := {"Cover": alternate_cover, "Magazine": alternate_magazine, "Optic": invalid_optic}
	_check(not manager.apply_attachment_loadout(weapon, changed, {"Optic": 0.75}).is_empty(), "missing prerequisite rejects the draft")
	_check(attachments.get_attachment_in_slot("Cover") == previous_cover and attachments.get_attachment_in_slot("Magazine") == previous_magazine
		and attachments.get_attachment_in_slot("Optic") == previous_optic, "rejected draft preserves all installed instances")
	_check(weapon.get_current_magazine_count() == 3 and weapon.get_reserve_ammo_count() == 5
		and is_equal_approx(attachments.get_rail_offset("Optic"), 0.25) and updates.count == 0,
		"rejected draft preserves ammunition and rail offset without publishing a change")
	_check(not manager.apply_attachment_loadout(weapon, {"Magazine": magazine}, {}).is_empty(), "missing core mount rejects the draft")

	changed.Optic = optic
	changed.Magazine = magazine
	_check(not manager.apply_attachment_loadout(weapon, changed, {"Optic": INF}).is_empty()
		and attachments.get_attachment_in_slot("Cover") == previous_cover and updates.count == 0,
		"invalid rail offset rejects the draft before swapping any attachments")
	_check(manager.apply_attachment_loadout(weapon, changed, {"Optic": 0.75}).is_empty(), "valid parent replacement applies")
	_check(attachments.get_attachment_in_slot("Cover").config == alternate_cover and attachments.get_attachment_in_slot("Optic").config == optic,
		"the installed parent makes its child slot available to the same commit")
	_check(attachments.get_attachment_in_slot("Magazine") == previous_magazine and weapon.get_current_magazine_count() == 3
		and is_equal_approx(attachments.get_rail_offset("Optic"), 0.75) and updates.count == 1,
		"successful commit preserves untouched attachments and emits one stats update")
	var other_weapon := BaseWeapon.new()
	_check(not manager.apply_attachment_loadout(other_weapon, original, {}).is_empty(), "a draft cannot be applied to a different weapon")
	other_weapon.free()
	manager.detach_attachment("Optic").free()
	manager.detach_attachment("Magazine").free()
	print(JSON.stringify({"status": "passed" if _failures == 0 else "failed", "failed": _failures}))
	get_tree().quit(0 if _failures == 0 else 1)


func _cover_config(label: String) -> AttachmentConfig:
	var config := AttachmentConfig.new()
	config.attachment_name = label
	config.attachment_type = AttachmentConfig.AttachmentType.RECEIVER_COVER
	var cover := BaseAttachment.new()
	var optic_slot := _slot("Optic", AttachmentSlot.SlotType.OPTIC_RAIL)
	cover.add_child(optic_slot)
	optic_slot.owner = cover
	config.attachment_scene = PackedScene.new()
	config.attachment_scene.pack(cover)
	cover.free()
	return config


func _magazine_config(capacity: int) -> MagazineConfig:
	var config := MagazineConfig.new()
	config.attachment_type = AttachmentConfig.AttachmentType.MAGAZINE
	config.no_visual = true
	config.magazine_capacity = capacity
	return config


func _slot(slot_name: String, slot_type: AttachmentSlot.SlotType) -> AttachmentSlot:
	var slot := AttachmentSlot.new()
	slot.slot_name = slot_name
	slot.slot_type = slot_type
	return slot


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)
