# PlayerRagdollSystem

**文件** `classes/player/system/player_ragdoll_system.gd`

**继承自** `Node`

## 职责

管理死亡或昏迷时从动画到物理模拟的切换，并在恢复时还原姿态。模型场景提供 `PhysicalBoneSimulator3D`、物理骨骼、关节和碰撞形状，`RagdollConfig` 提供运行时参数。玩家根节点协调控制权、主碰撞体与相机。

## 阶段与信号

| 阶段 | 说明 |
|---|---|
| `INACTIVE` | 角色由正常动画驱动 |
| `DEATH_ANIMATION` | 播放死亡动画并等待切换到物理模拟 |
| `RAGDOLL_PHYSICS` | 预制物理骨骼正在模拟 |

`current_phase` 提供当前阶段，`is_active` 表示流程已进入动画或物理阶段。排队中的启动请求仍处于 `INACTIVE`。

| 信号 | 参数 | 触发时机 |
|---|---|---|
| `ragdoll_enabled` | — | 本轮流程已启动 |
| `death_animation_started` | `anim_name: String` | 开始播放死亡动画 |
| `ragdoll_physics_started` | — | 物理模拟启动并施加初始速度和冲量后 |
| `ragdoll_disabled` | — | `disable()` 停止已激活的流程并恢复状态后 |

## 初始化

`initialize(skeleton, animator, animation_tree, config, weapon_mount, first_person = true)` 绑定模型骨架和动画节点。配置、动画节点和武器挂点可省略。AI 传入 `first_person = false`，沿用模型的世界渲染层。

初始化会遍历骨架下的显式子节点，要求找到一个预制模拟器和至少一块可绑定到骨架的物理骨骼。当前 SWAT 模型提供 11 块预制物理骨骼。质量、阻尼和额外碰撞遮罩来自配置；骨骼统一使用 `Ragdoll` 层，与场景、其他布娃娃及掉落武器碰撞，不与活体移动胶囊或弹壳接触。启用自碰撞时，为父子、同父和两代以内的祖先／后代设置碰撞例外。

活体移动胶囊使用 `PlayerBody` 层，仍与场景和其他活体胶囊碰撞。预制物理骨骼仅在模拟时启用碰撞；未启动或复活后不参与查询。尸体虽不阻挡移动，却仍是枪口、探头和弹道查询的目标：枪口贴近尸体时会阻止开火和举镜，探头碰到尸体时会收回到可用的角度。

重复初始化会取消排队的启动，结束旧模型的模拟并还原其状态。若玩家仍处于布娃娃状态，`BasePlayer` 会把相机和模拟绑定到新模型，并以默认参数重新启动。

## 公开方法

### `enable(death_type, impact_direction, impact_energy_j, impact_mass_kg, impact_damage_type, inherited_velocity)`

保存骨骼姿态和动画启用状态，停用动画树。如果允许播放死亡动画且目标片段存在，先播放片段并等待 `death_anim_to_ragdoll_time`。其他情况直接进入物理阶段。物理启动时隐藏武器挂点，调整第一人称网格渲染层，并应用继承速度和冲量。

`DeathType` 用于选择默认动画和冲击方向。调用方可以传入明确的世界空间冲击方向。

### `enable_deferred(...)`

使用与 `enable()` 相同的参数，在延迟调用中启动。玩家从物理回调发起的请求走此入口。`disable()` 和 `initialize()` 都可以取消排队中的启动。

### `disable()`

停止模拟或死亡动画，恢复保存的骨骼姿态、动画启用状态、网格渲染层和武器挂点可见性，然后回到 `INACTIVE`。复活和恢复意识都由玩家动画控制器重新进入移动状态机。

### `set_weapon_mount(weapon_mount)`

绑定进入物理阶段时需要隐藏的挂点。模型装配建立最终武器挂点后可以再次调用。

### `set_force_provider(provider)`

接入可选的 `ForceReceiver`。满足冲量计算条件时优先消费缓存的冲量，否则按配置和命中参数计算。匹配上半身关键词的骨骼按各自质量比例分配冲量。继承速度应用到所有匹配的物理骨骼。[ForceSystem](ForceSystem.md)

## 验证

`tests/player_ragdoll_runner.tscn` 覆盖同帧复活、死亡动画中断、模型重载、意识恢复、尸体接触、枪口和探头遮挡。
