# WeaponConfig

**文件路径：** `classes/weapon/weapon_config.gd`
**继承自：** `Resource`

## 功能概述

武器参数资源，保存机匣本体属性、后座物理基准、模型/动画表现、ADS 与握持设置，以及默认配件列表。枪管、枪机框和弹匣的专属参数由对应的配件配置保存。`BaseWeapon.initialize(cfg)` 将资源注入武器实例。

## 配置参数（@export var）

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `weapon_name` | `String` | `"Unnamed Weapon"` | 武器显示名称 |
| `weapon_type` | `String` | `"rifle"` | 武器种类标识（rifle / smg / shotgun / pistol 等） |
| `action_type` | `String` | `"gas_operated"` | 自动方式：gas_operated / blowback / bolt_action / manual |
| `open_bolt` | `bool` | `false` | true = 开膛待击（MG42），false = 闭膛待击（M4A1） |
| `cycle_rate` | `float` | `600.0` | 理论射速（RPM），实际射速受枪机循环时间制约 |
| `fire_modes` | `Array[String]` | `["safe","semi","auto"]` | 可选射击模式列表，按循环顺序排列 |
| `default_fire_mode` | `String` | `"semi"` | 武器出生时的默认射击模式 |
| `logic_enabled` | `bool` | `false` | 武器逻辑总开关；关闭时模型可显示，但不执行击发、换弹、后座和故障逻辑 |
| `weight` | `float` | `3.5` | 武器重量（kg，含空弹匣） |
| `weight_affects_movement` | `bool` | `true` | 重量是否影响玩家移动速度 |
| `weapon_scene` | `PackedScene` | — | 武器 3D 场景 |
| `weapon_length` | `float` | `0.75` | 武器长度（m），供持枪表现使用 |
| `ads_time` / `ads_center_offset` / `ads_fov_override` | `float` / `Vector3` | `0.25` / `(0,-0.1,-0.05)` / `-1` | ADS 时间、无瞄准锚点时的中心偏移及可选 FOV 覆盖 |
| `presentation_config` | `WeaponPresentationConfig` | — | 腰射/ADS 持枪、惯性、呼吸及遮挡表现配置 |
| `default_attachment_configs` | `Array[AttachmentConfig]` | `[]` | 装备武器时按顺序尝试自动安装的预设配件 |
| `origin_country` | `String` | `"Russia"` | 原产国 |
| `era` | `String` | `"Modern"` | 时代（"Cold War" / "Modern" / "Modernized"） |
| `use_ballistic_simulation` | `bool` | `true` | 是否使用飞行弹丸模拟 |

## 依赖关系
- **依赖：** 无（纯数据资源）
- **被依赖：** `BaseWeapon`、`BoltComponent`、`AmmoComponent`、`FireControlComponent`、`GasComponent`、`RecoilComponent`、`EjectionComponent`、`WeaponManager`

## 注意事项

- 枪管物理数据（`barrel_length`、`muzzle_velocity`、弹头/装药质量等）来自 `BarrelConfig`；枪机和弹匣数据分别来自 `BoltCarrierConfig`、`MagazineConfig`。
- `hipfire_spread`、`ads_spread` 及旧后座角度字段仅为旧资源兼容而序列化，不参与当前弹道精度或后座计算。后座由 `RecoilPhysicsModel` 根据质量、质心、惯量、枪口燃气与支撑点计算。
- 配件槽位以武器场景中的 `AttachmentSlot` 为准；`supported_slots` 和 `default_attachment_slots` 为兼容字段/可选旧式预设映射。
- 一个 `.tres` 文件对应一把武器，不同武器不共享同一个资源实例。
