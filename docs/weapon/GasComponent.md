# GasComponent

**文件路径：** `classes/weapon/gas_component.gd`
**继承自：** `Node`

## 功能概述

用经验公式估算子弹经过导气孔至枪机开始后坐的延时。枪管长度与枪口初速来自当前 `BarrelConfig`，通过 `reconfigure()` 注入；`WeaponConfig` 仅为兼容旧初始化接口而传入。

## 初始化

### `initialize(cfg: WeaponConfig) -> void`

在武器实例创建后由 `BaseWeapon` 调用，保存 `WeaponConfig` 兼容引用。

### `reconfigure(barrel_cfg: BarrelConfig) -> void`

枪管配件装卸或更换时，由 `BaseWeapon` 传入新枪管配置以更新延时计算参数。

## 信号（Signals）

此组件无信号。

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| `config` | `WeaponConfig` | 武器配置引用，由 `initialize()` 注入 |

## 公开方法（Methods）

### `get_delay_time() -> float`
计算从子弹经过导气孔到枪机开始后坐的延时（秒）。未注入枪管时使用脚本默认值：枪管长 `0.415 m`、枪口初速 `900 m/s`。

计算方式：
1. 读取最近一次 `reconfigure()` 提供的枪管长度与枪口初速。
2. 返回 `(_barrel_length / _muzzle_velocity) * 0.3`。

当枪口初速小于或等于 0 时返回 `0.001` 秒。

## 依赖关系

- **依赖：** `BarrelConfig`（由 `BaseWeapon` 注入枪管长度和枪口初速）
- **被依赖：** `BaseWeapon` 持有此组件，在击发后调用 `get_delay_time()` 获取延时，然后启动计时器，计时结束后再触发枪机后坐流程

## 注意事项

- 当前实现为纯经验公式，30% 系数不区分短行程活塞、长行程活塞或导气孔位置。
- `muzzle_velocity <= 0` 时返回 `0.001` 秒，不会除零。
- 此组件不模拟导气压力、活塞力等物理量，仅输出一个延时时间，实际的枪机运动速度由 `BoltComponent` 的 `bolt_speed_open` 控制。
