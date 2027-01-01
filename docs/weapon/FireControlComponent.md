# FireControlComponent

**文件路径：** `classes/weapon/fire_control_component.gd`
**继承自：** `Node`

## 功能概述

模拟扳机组、阻铁和保险的完整击发控制逻辑。根据当前射击模式（`safe` / `semi` / `burst` / `auto`）决定是否允许击发。半自动和点射使用 `_trigger_reset` 保证扣扳机前已完成复位。

## 初始化

### `initialize(cfg: WeaponConfig) -> void`

在武器实例创建后由 `BaseWeapon` 调用，将 `WeaponConfig` 引用存入 `config`，供 `set_fire_mode()` 校验武器支持的模式。

## 信号（Signals）

| 信号 | 参数 | 触发时机 |
|------|------|---------|
| `trigger_pulled` | 无 | 扳机被扣下且通过当前模式的击发检查 |
| `trigger_released` | 无 | 扳机被松开，`_trigger_reset` 已置为 `true` |
| `burst_started` | 无 | 点射模式开始一组点射 |

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| `config` | `WeaponConfig` | 武器配置引用，由 `initialize()` 注入 |

## 公开方法（Methods）

### `press_trigger() -> void`
模拟扣下扳机。当前模式由 `set_fire_mode()` 设置并校验：
- `"safe"`：保险状态，直接返回，不发出任何信号。
- `"semi"`：半自动，仅当 `_trigger_reset == true` 时 emit `trigger_pulled` 并将 `_trigger_reset` 置为 `false`，防止按住扳机连发。
- `"auto"`：全自动，每次调用都 emit `trigger_pulled`，由上游通过 `trigger_held` 控制是否持续调用。
- `"burst"`：若扳机已复位，发出 `burst_started` 和 `trigger_pulled`；剩余点射由 `BaseWeapon` 根据 `WeaponConfig.burst_count` 续打。

### `release_trigger() -> void`
模拟松开扳机，将 `_trigger_reset` 复位为 `true` 并 emit `trigger_released`。半自动模式下必须调用此方法才能允许下一次击发。

## 依赖关系

- **依赖：** `WeaponConfig`（`set_fire_mode()` 校验模式是否列在 `fire_modes` 中）
- **被依赖：** `BaseWeapon` 持有此组件，在玩家输入时调用 `press_trigger()` / `release_trigger()`，并订阅 `trigger_pulled` 信号以触发实际击发流程

## 注意事项

- 射击模式通过 `set_fire_mode()` 校验；未配置或不支持的模式会返回 `false`，不会覆盖当前模式。
- `"auto"` 模式下 `press_trigger()` 本身不含循环，需要上游每帧或每个弹道循环结束后重复调用才能实现持续射击。
- 点射次数与续打逻辑由 `BaseWeapon` 管理；`FireControlComponent` 只发出一组点射开始信号和首发击发信号。
- `_trigger_reset` 初始值为 `true`，武器生成后无需额外初始化即可立即击发。
