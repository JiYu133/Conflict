# BasePlayer

**文件路径：** `classes/player/base_player.gd`
**继承自：** `CharacterBody3D`

## 功能概述

玩家实体的组合根。负责在 `_ready()` 时创建并初始化子系统，管理信号连接，并对外暴露玩家生命周期（死亡/复活）与可控状态的公开 API。核心组件挂在玩家下，具体 HUD 和菜单由 `PlayerUILayer` 持有，玩家保留兼容引用。

## 初始化

`_ready()` 调用 `_initialize_subsystems()`，按以下顺序完成初始化：

1. `_create_core_subsystems()` 创建核心组件。
2. `_initialize_controllers()` 初始化控制器并注入配置及状态提供者。
3. `_initialize_combat_feedback()` 初始化碰撞、医疗表现、体力、音频及 `PlayerWeaponFeedback`。
4. `_create_ui_subsystems()` 为本地玩家创建 `PlayerUILayer` 等组件，AI 跳过本地 UI。
5. `_connect_signals()` 连接组件事件；随后按配置加载角色模型。

`PlayerModelManager` 将模型实例挂到玩家下并发出 `model_loaded`。`_on_model_loaded()` 依次初始化布娃娃、应用模型朝向和姿态、绑定动画与骨骼、启用视角、接入武器挂点和装备初始武器。AI 可通过 `begin_deferred_model_load()` 分帧加载模型和装备。

## 组件边界

- `StanceController` 提供姿态值和俯卧混合值。`BasePlayer` 将这些值传给 `PlayerCollisionController` 与 `PlayerModelManager`，分别由它们计算备用胶囊和模型 Y 偏移。碰撞控制器自行管理俯卧结束后的包络采样延时，空间不足时通过 `transition_blocked` 通知姿态控制器回退。
- 站姿与蹲姿切换请求通过 `stance_target_changed` 通知移动控制器。移动控制器收到蹲姿目标时立即退出疾跑，并在姿态过渡期间检查当前高度和目标高度。
- `PlayerUILayer.is_capturing_input()` 提供本地界面的输入占用状态。本地玩家通过控制权检查后，把武器键位交给 `WeaponManager`。`WeaponManager` 发出 `aim_input_requested`，由 `BasePlayer` 协调冲刺抑制与 ADS。
- 本地玩家失去控制权时，`PlayerControlState` 通知 `BasePlayer` 清除按住的扳机、等待续发的点射和 ADS 状态。
- `BasePlayer` 协调死亡、昏迷、复活及遭遇战出生涉及的控制权、动画、布娃娃、碰撞体与本地表现。

## 信号（Signals）

| 信号 | 参数 | 触发时机 |
|------|------|---------|
| `died` | 无 | `is_alive` 从 `true` 变为 `false` 时 |
| `revived` | 无 | `is_alive` 从 `false` 变为 `true` 时 |
| `faction_changed` | `new_faction: Faction` | 阵营变更时（枚举值已定义，信号声明存在，当前未见主动 emit） |

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| `player_config` | `PlayerConfig` | 玩家配置资源，在编辑器中赋值 |
| `is_alive` | `bool` | 存活状态；setter 自动切换 `controllable` 并发射 `died`/`revived` 信号 |
| `controllable` | `bool` | 是否接受控制输入 |
| `faction` | `Faction` | 玩家阵营，枚举值为 `RU`、`UA`、`None` |
| `model_manager` | `PlayerModelManager` | 模型管理子系统引用 |
| `camera_controller` | `PlayerCameraController` | 摄像机控制子系统引用 |
| `ragdoll_system` | `PlayerRagdollSystem` | 布娃娃系统引用 |
| `movement_controller` | `PlayerMovementController` | 移动控制器引用 |
| `collision_controller` | `PlayerCollisionController` | 主环境碰撞体唯一所有者 |
| `ik_rig` | `IKRig` | 双臂握枪 + 双脚贴地 IK |
| `weapon_manager` | `WeaponManager` | 武器管理器引用 |
| `weapon_feedback` | `PlayerWeaponFeedback` | 后坐力分配、换枪接线和携行重量同步 |
| `ui_layer` | `PlayerUILayer` | 本地玩家界面装配层；AI 为空 |
| `animation_controller` | `PlayerAnimationController` | 动画控制器引用 |

医疗 hitbox 包络以 `Callable -> AABB` 注入碰撞控制器。移动与相机控制器直接订阅 `stance_changed`。

## 公开方法（Methods）

### `die() -> void`
将 `is_alive` 设为 `false`，启用布娃娃系统。若玩家已死亡则直接返回。

### `revive() -> void`
将 `is_alive` 设为 `true`，禁用布娃娃系统。若玩家已存活则直接返回。

### `set_controllable(enabled: bool) -> void`
设置基础控制权并记录日志。`PlayerControlState` 结合存活状态和各组件的临时锁计算实际控制权，移动控制器在自己的更新周期处理控制权丢失。

### `reload_model() -> void`
热重载模型，重新调用 `model_manager.load_model()` 并走正常的 `model_loaded` 绑定流程。

## 依赖关系

- **依赖：** `PlayerConfig`、`PlayerModelManager`、`PlayerCameraController`、`PlayerRagdollSystem`、`PlayerMovementController`、`IKRig`、`WeaponManager`、`PlayerAnimationController`、`WeaponObstructionDetector`、`GlobalLogger`
- **被依赖：** 场景树中的具体玩家场景节点；其他需要访问玩家子系统的外部系统

## 注意事项

- `faction_changed` 信号已声明但代码中暂无主动 emit，外部若依赖该信号需自行调用或扩展 setter。
- 模型加载前骨骼和武器挂点可能尚未就绪，组件应通过注入的状态提供者处理这种情况。
