class_name AttachmentManager
extends Node

# ════════════════════════════════════════════════════════════════════════
# 配件管理器 (AttachmentManager)
# ════════════════════════════════════════════════════════════════════════
# 作用：一把武器上挂一个 AttachmentManager，它负责：
#   1. 扫描武器场景里所有的 AttachmentSlot
#   2. 接受玩家的装备/卸载请求，管理配件节点的场景树归属
#   3. 汇总所有配件的数值修正，缓存结果以避免重复遍历
#
# 对齐方式：
#   AttachmentSlot 本身就是 Marker3D，在武器/配件场景里放置到接口位置。
#   配件作为 AttachmentSlot 的子节点挂载，transform = IDENTITY 即贴合接口。
#
# 层级槽位：
#   配件自身可以在其 .tscn 场景里包含子 AttachmentSlot（如机匣盖带导轨槽）。
#   装上配件时自动扫描并注册这些新槽；卸下时自动清理。
# ════════════════════════════════════════════════════════════════════════

signal attachment_equipped(slot: AttachmentSlot, attachment: BaseAttachment)
signal attachment_detached(slot: AttachmentSlot, attachment: BaseAttachment)
signal attachments_changed()

## 配件场景里标记装配面的 Marker3D 节点名，存在时用它对准槽位
const SNAP_POINT_NAME := "SnapPoint"
## 记录导轨配件对齐后、未叠加 rail_offset 时的基准 Z，供滑动条重复调整
const META_RAIL_BASE_Z := "_rail_base_z"
## 保存实例自己的导轨偏移，避免修改共享的 AttachmentConfig 资源
const META_RAIL_OFFSET := "_rail_offset"

var parent_weapon: BaseWeapon
var _weapon_root: Node
var _slots: Dictionary = {}  # {String: AttachmentSlot}

# 数值缓存（attachments_changed 时重建）
var _cache_ads_speed: float = 0.0
var _cache_weight: float = 0.0
var _cache_length: float = 0.0
var _cache_mag_bonus: int = 0
var _cache_suppresses_flash: bool = false
var _cache_suppresses_sound: bool = false
var _cache_magnification: float = 1.0
var _cache_fov: float = -1.0


# ──────────────────────────── 初始化 ────────────────────────────

func initialize(weapon: BaseWeapon, weapon_root: Node) -> void:
	parent_weapon = weapon
	_weapon_root = weapon_root
	_scan_slots(weapon_root, _slots)
	attachments_changed.connect(_rebuild_cache)
	GlobalLogger.debug("AttachmentMgr", "找到 %d 个挂载点" % _slots.size())


func _scan_slots(root: Node, slots: Dictionary, skipped: Array[BaseAttachment] = []) -> void:
	for child in root.get_children():
		if child is BaseAttachment and skipped.has(child):
			continue
		if child is AttachmentSlot:
			var key: String = child.get_slot_key()
			if slots.has(key):
				push_warning("[AttachmentMgr] 挂载点名称重复，已忽略后者: %s" % key)
			else:
				slots[key] = child
		if child.get_child_count() > 0:
			_scan_slots(child, slots, skipped)


# ──────────────────────────── 公开接口 ────────────────────────────

func get_slot_names() -> Array[String]:
	var names: Array[String] = []
	for k in _slots:
		names.append(k as String)
	return names

## 把配件装到指定槽位
func equip_to_slot(attachment: BaseAttachment, slot_name: String) -> bool:
	if not _slots.has(slot_name):
		push_error("[AttachmentMgr] 找不到挂载点: %s" % slot_name)
		return false

	var slot: AttachmentSlot = _slots[slot_name]
	var ok := slot.attach(attachment)
	if ok:
		attachment.parent_weapon = parent_weapon
		_place_attachment(attachment, slot)
		# 配件自身可能带有子槽位（如机匣盖带导轨槽），装上后扫描新增槽位
		_scan_slots(attachment, _slots)
		attachment_equipped.emit(slot, attachment)
		attachments_changed.emit()
	return ok


## 从指定槽位卸下配件
func detach_from_slot(slot_name: String) -> BaseAttachment:
	if not _slots.has(slot_name):
		return null

	var slot: AttachmentSlot = _slots[slot_name]
	var att := slot.detach()
	if att:
		# 先清理这个配件带来的所有子槽位
		_remove_child_slots(att)
		if att.get_parent():
			att.get_parent().remove_child(att)
		attachment_detached.emit(slot, att)
		attachments_changed.emit()
	return att


## Validate the final slot tree before changing live mounts or weapon state.
## Draft entries for slots hidden by a removed parent are left out of the loadout.
func apply_loadout(configs: Dictionary, offsets: Dictionary) -> String:
	for key in offsets:
		var offset = offsets[key]
		if not (key is String or key is StringName) or not (offset is float or offset is int) or not is_finite(float(offset)):
			return "无效的导轨偏移：%s" % str(key)
	var planned_slots: Dictionary = {}
	var planned_attachments: Dictionary = {}
	var created: Array[BaseAttachment] = []
	var error := _plan_loadout(configs, planned_slots, planned_attachments, created)
	if not error.is_empty():
		for attachment in created:
			attachment.free()
		return error
	_commit_loadout(planned_slots, planned_attachments, offsets)
	return ""


func _plan_loadout(configs: Dictionary, slots: Dictionary, attachments: Dictionary, created: Array[BaseAttachment]) -> String:
	var installed := get_all_attachments()
	_scan_slots(_weapon_root, slots, installed)
	var slot_names := slots.keys()
	var index := 0
	var occupied_types: Dictionary = {}
	while index < slot_names.size():
		var key: String = slot_names[index]
		index += 1
		var slot: AttachmentSlot = slots[key]
		var requested = configs.get(key)
		if requested != null and not requested is AttachmentConfig:
			return "无效的配件配置：%s" % key
		var cfg := requested as AttachmentConfig
		if not cfg:
			if slot.is_core():
				return "缺少核心配件：%s" % key
			continue
		if not slot.can_accept_attachment(cfg):
			return "配件 %s 无法装入 %s" % [cfg.attachment_name, key]
		var attachment := slot.current_attachment
		if not attachment or attachment.config != cfg:
			attachment = AttachmentFactory.create(cfg, parent_weapon)
			if not attachment:
				return "无法加载配件：%s" % cfg.attachment_name
			created.append(attachment)
		attachments[key] = attachment
		occupied_types[slot.slot_type] = int(occupied_types.get(slot.slot_type, 0)) + 1
		_scan_slots(attachment, slots, installed)
		if slots.size() != slot_names.size():
			slot_names = slots.keys()

	for key in attachments:
		var attachment: BaseAttachment = attachments[key]
		var slot: AttachmentSlot = slots[key]
		for required_type in attachment.config.required_slots:
			var own_slot := int(required_type == slot.slot_type)
			if int(occupied_types.get(required_type, 0)) <= own_slot:
				return "配件 %s 缺少前置槽位 %s" % [attachment.config.attachment_name, AttachmentSlot.SlotType.keys()[required_type]]
	return ""


func _commit_loadout(slots: Dictionary, attachments: Dictionary, offsets: Dictionary) -> void:
	var detached: Dictionary = {}
	var equipped: Dictionary = {}
	var previous_slots := get_slots()
	previous_slots.reverse()
	for slot in previous_slots:
		var key := slot.get_slot_key()
		var attachment := slot.current_attachment
		if not attachment or (slots.get(key) == slot and attachments.get(key) == attachment):
			continue
		slot.detach()
		if attachment.get_parent():
			attachment.get_parent().remove_child(attachment)
		detached[slot] = attachment

	_slots = slots
	for key in attachments:
		var slot: AttachmentSlot = slots[key]
		var attachment: BaseAttachment = attachments[key]
		if slot.current_attachment == attachment:
			continue
		slot.attach_validated(attachment)
		_place_attachment(attachment, slot)
		equipped[slot] = attachment
	for key in offsets:
		set_rail_offset(key, float(offsets[key]))

	for slot in detached:
		var attachment: BaseAttachment = detached[slot]
		attachment_detached.emit(slot, attachment)
		attachment.queue_free()
	for slot in equipped:
		attachment_equipped.emit(slot, equipped[slot])
	if not detached.is_empty() or not equipped.is_empty():
		attachments_changed.emit()


## 递归移除某节点下所有已注册的子槽位（卸载配件时清理它带来的槽）
func _remove_child_slots(root: Node) -> void:
	for child in root.get_children():
		if child is AttachmentSlot:
			var key: String = child.get_slot_key()
			if _slots.get(key) == child:
				if child.is_occupied:
					detach_from_slot(key)
				_slots.erase(key)
		if child.get_child_count() > 0:
			_remove_child_slots(child)


func get_slot(slot_name: String) -> AttachmentSlot:
	return _slots.get(slot_name, null)

func get_slots() -> Array[AttachmentSlot]:
	var result: Array[AttachmentSlot] = []
	for value in _slots.values():
		var slot: AttachmentSlot = value
		result.append(slot)
	return result

## 优先按配件声明的 preferred_slot_names 匹配，再按当前已注册槽位顺序回退。
func find_first_available_slot_for(cfg: AttachmentConfig) -> AttachmentSlot:
	for slot_name in cfg.get_preferred_slot_names():
		var slot := get_slot(slot_name)
		if slot and not slot.is_occupied and slot.can_accept_attachment(cfg):
			return slot
	for value in _slots.values():
		var slot: AttachmentSlot = value
		if not slot.is_occupied and slot.can_accept_attachment(cfg):
			return slot
	return null

func get_all_attachments() -> Array[BaseAttachment]:
	var result: Array[BaseAttachment] = []
	for slot in _slots.values():
		if slot.is_occupied:
			result.append(slot.current_attachment)
	return result

func get_attachment_in_slot(slot_name: String) -> BaseAttachment:
	var slot := get_slot(slot_name)
	if slot and slot.is_occupied:
		return slot.current_attachment
	return null


## Returns the first installed config with this script in slot registration order.
func get_attachment_config(config_script: Script) -> AttachmentConfig:
	for slot in _slots.values():
		var attachment: BaseAttachment = slot.current_attachment
		if slot.is_occupied and attachment and attachment.config and attachment.config.get_script() == config_script:
			return attachment.config
	return null


## 返回指定类型的第一个已装配配件。
## 管理器只提供查询，不承担配件行为或武器逻辑。
func get_attachment_of_type(attachment_type: AttachmentConfig.AttachmentType) -> BaseAttachment:
	for att in get_all_attachments():
		if att and att.config and att.config.attachment_type == attachment_type:
			return att
	return null


# ──────────────────────────── 节点挂载 ────────────────────────────

## 将配件作为 AttachmentSlot 的子节点挂载
## 对齐规则：
##   1. 配件场景里若有名为 SnapPoint 的 Marker3D，把它对准 AttachmentSlot
##      （美术手动标记装配面，不依赖运行时 AABB 计算）
##   2. 没有 SnapPoint 则回退到原点对齐（transform = IDENTITY）
## 若配件配置了 rail_offset，在对齐结果上叠加 Z 轴偏移；rail_adjustable 只控制 UI 是否可滑动。
func _place_attachment(att: BaseAttachment, slot: AttachmentSlot) -> void:
	if att.config.no_visual:
		return
	slot.add_child(att)
	var snap := att.find_child(SNAP_POINT_NAME, true, false) as Marker3D
	if snap:
		att.transform = _relative_transform(att, snap).inverse()
	else:
		att.transform = Transform3D.IDENTITY
	if att.config.rail_adjustable or not is_zero_approx(att.config.rail_offset):
		var clamped := clampf(att.config.rail_offset, att.config.rail_offset_min, att.config.rail_offset_max)
		att.set_meta(META_RAIL_BASE_Z, att.position.z)
		att.set_meta(META_RAIL_OFFSET, clamped)
		att.position.z += clamped


## 计算 descendant 相对 ancestor 的变换（沿父链累乘，不依赖场景树全局状态）
func _relative_transform(ancestor: Node3D, descendant: Node3D) -> Transform3D:
	var result := Transform3D.IDENTITY
	var node: Node3D = descendant
	while node and node != ancestor:
		result = node.transform * result
		node = node.get_parent() as Node3D
	return result


## 调整指定槽位配件的导轨偏移（供改装 UI 的滑动条调用）
## offset 会被 clamp 到配件自身的 rail_offset_min/max 范围内
func set_rail_offset(slot_name: String, offset: float) -> void:
	var att := get_attachment_in_slot(slot_name)
	if not att or not att.config.rail_adjustable:
		return
	var clamped := clampf(offset, att.config.rail_offset_min, att.config.rail_offset_max)
	att.set_meta(META_RAIL_OFFSET, clamped)
	var base_z: float = att.get_meta(META_RAIL_BASE_Z) if att.has_meta(META_RAIL_BASE_Z) else att.position.z
	att.position.z = base_z + clamped


## 获取指定槽位配件当前的导轨偏移值
func get_rail_offset(slot_name: String) -> float:
	var att := get_attachment_in_slot(slot_name)
	if not att:
		return 0.0
	return att.get_meta(META_RAIL_OFFSET) if att.has_meta(META_RAIL_OFFSET) else att.config.rail_offset


# ──────────────────────────── 数值缓存重建 ────────────────────────────

func _rebuild_cache() -> void:
	var atts := get_all_attachments()
	_cache_ads_speed = 0.0
	_cache_weight = 0.0
	_cache_length = 0.0
	_cache_mag_bonus = 0
	_cache_suppresses_flash = false
	_cache_suppresses_sound = false
	_cache_magnification = 1.0
	_cache_fov = -1.0
	for att in atts:
		_cache_ads_speed += att.get_ads_speed_modifier()
		_cache_weight += att.get_weight()
		_cache_length += att.get_length_modifier()
		if att.suppresses_muzzle_flash():
			_cache_suppresses_flash = true
		if att.suppresses_sound():
			_cache_suppresses_sound = true
		if att is ExtendedMagAttachment:
			_cache_mag_bonus += att.get_extra_capacity()
		if att is OpticAttachment:
			_cache_magnification = max(_cache_magnification, att.get_magnification())
			var fov := att.get_fov_override()
			if fov > 0.0:
				_cache_fov = fov


# ──────────────────────────── 数值查询（读缓存） ────────────────────────────

func get_total_ads_speed_modifier() -> float:
	return _cache_ads_speed

func get_total_attachment_weight() -> float:
	return _cache_weight

func get_total_length_modifier() -> float:
	return _cache_length

func get_total_magazine_capacity_bonus() -> int:
	return _cache_mag_bonus

func suppresses_muzzle_flash() -> bool:
	return _cache_suppresses_flash

func suppresses_sound() -> bool:
	return _cache_suppresses_sound

func get_magnification() -> float:
	return _cache_magnification

func get_fov_override() -> float:
	return _cache_fov


func get_active_optic() -> OpticAttachment:
	for att in get_all_attachments():
		if att is OpticAttachment and (att as OpticAttachment).is_optic_active():
			return att as OpticAttachment
	return null
