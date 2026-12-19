# PlayerMovementController

**文件路径：** `classes/player/controller/player_movement_controller.gd`
**继承自：** `Node`

## 功能概述

处理玩家（`CharacterBody3D`）的全部移动逻辑。在 `_physics_process` 中每帧运行，实现地面移动、空中漂移、跳跃与重力。相较于基础移动系统，新增了起步爆发、步态波动、基于 dot product 的转向减速、停止卸力以及横向/后退方向速度上限五项机制。由 `BasePlayer._initialize_subsystems()` 创建并初始化。

本组件不拥有主碰撞胶囊，也不负责模型姿态偏移。组合根通过公开的 `apply_stance_value()` 传入纯数值；该方法只切换移动状态和速度上限。

## 初始化

### `initialize(player: CharacterBody3D, config: PlayerConfig) -> void`

传入玩家根节点和配置资源。将内部速度向量 `_velocity` 清零，存储两个引用供后续每帧使用。必须在节点进入场景树后、首个 `_physics_process` 执行前调用。

## 信号（Signals）

| 信号 | 参数 | 触发时机 |
|------|------|---------|
| `jumped` | 无 | 玩家按下跳跃键且在地面时 |
| `landed` | 无 | `is_on_floor()` 出现上升沿（从空中落回地面的第一帧） |
| `started_running` / `stopped_running` | 无 | AI 进入／退出主动小跑时 |
| `started_sprinting` / `stopped_sprinting` | 无 | 进入／退出疾跑时 |

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| （无公开导出属性） | — | 全部状态均为私有变量 |

## 公开方法（Methods）

### `initialize(player: CharacterBody3D, config: PlayerConfig) -> void`

见"初始化"章节。

### `is_running() -> bool`

返回 AI 是否处于主动小跑步态。本地小跑动画由实际速度驱动。

### `is_sprinting() -> bool`

返回当前移动速度目标是否为疾跑速度。

### `clear_locomotion_state() -> void`

清除主动步态、疾跑抑制、起步爆发计时、步态相位和“上一帧有输入”等状态。退出疾跑或小跑时发出对应的停止信号。

控制器在失去控制权，以及玩家死亡或进入布娃娃状态时清理移动状态。

## 内部逻辑说明

每帧 `_physics_process` 按以下顺序执行：

1. **控制权检查** — 玩家不可控时先清理移动状态；死亡或布娃娃状态直接清零速度，其他接管状态继续应用重力、地面贴合和水平制动后调用 `move_and_slide()`，但不再读取移动输入
2. **读取输入方向** — 从 `move_left/right/forward/backward` 四轴合成二维输入向量
3. **选择步态** — 本地角色在有前进输入、站姿允许且满足体力和伤情条件时，按住 Shift（`sprint`）即可疾跑。松开后立即恢复步行速度目标，不保留短按切换状态。AI 可通过虚拟输入主动请求小跑或疾跑。
4. **地面水平速度**
   - 本地玩家使用 `walk_speed` 或 `sprint_speed`。AI 主动小跑时使用 `run_speed`。下蹲速度仍按姿态插值。
   - 横向移动乘以 `lateral_speed_ratio`，后退乘以 `backward_speed_ratio`
   - 通过 dot product 计算速度方向与输入方向夹角，进行转向减速
   - 起步边沿触发爆发计时器，短暂提升速度倍率
   - 使用 `move_toward` 向目标速度加速
   - 在速度方向叠加 sin 波动（步态波动），模拟重心摆动
   - 无输入时以 `stop_brake_strength` 快速制动并重置步态相位
5. **空中水平速度** — 使用 `air_acceleration` / `air_deceleration` 进行有限空中控制
6. **跳跃** — `jump` 动作刚按下且在地面时，设置 `_velocity.y` 并发出 `jumped`
7. **重力** — 不在地面时每帧累减 `gravity * delta`；落地后将 `_velocity.y` 钳制到 `PlayerConfig.floor_snap_velocity`（默认 `-0.5`），防止下坡时向下速度持续累积
8. **应用移动** — 写入 `_player.velocity` 并调用 `move_and_slide()`，再将碰撞后实际速度同步回 `_velocity`
9. **落地检测** — 检测 `is_on_floor()` 上升沿并发出 `landed`

松开 Shift 后，速度按地面加速度逐步回落。动画控制器以实际水平速度混合 Walk、Run 和 Sprint，所以小跑动画在加速和减速时都会出现。[PlayerAnimationController](PlayerAnimationController.md)

## 依赖关系

- **依赖：** `PlayerConfig`（读取全部速度/物理参数）、`CharacterBody3D`（调用 `move_and_slide()`）、Godot 内置 `Input` 单例
- **被依赖：** `BasePlayer`（创建并持有引用）、`PlayerCameraController`（监听 `jumped`/`landed` 信号用于落地冲击效果）、`PlayerAnimationController`（查询 `is_running()`）

## 注意事项

- 步态波动直接修改速度向量，会影响 `PlayerCameraController` 读取的速度值，进而轻微影响头部摆动振幅计算。
- 转向减速公式使用世界空间 XZ 平面的二维 dot product，急转弯（≈90°）约损失 35–50% 速度，取决于 `turn_decel_factor` 的值。
- `_velocity` 在每帧末从 `_player.velocity` 同步回来，确保碰撞响应（如撞墙停速）被正确反映到下一帧的计算中。
- 玩家暂时不可控但仍存活时，水平制动不依赖 `is_on_floor()`：即使角色在空中或斜坡判定过渡中打开菜单，也会持续消化已有 XZ 速度，避免无输入滑行。
