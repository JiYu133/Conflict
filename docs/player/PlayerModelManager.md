# PlayerModelManager

**文件路径：** `classes/player/player_model_manager.gd`  
**继承自：** `Node`

## 功能概述

负责加载和卸载玩家的 3D 模型场景，实例化后自动查找并缓存骨骼系统（Skeleton3D）、动画播放器（AnimationPlayer）和动画树（AnimationTree）。主环境碰撞体由 `PlayerCollisionController` 独占，本组件不再创建或修改碰撞体。

## 初始化

该类无独立的 `initialize()` 方法，通过 `load_model(player_config)` 完成初始化：

- **调用时机：** 在 `BasePlayer` 完成自身初始化后调用，通常在 `_ready()` 阶段。
- **参数：** `player_config: PlayerConfig` — 包含 `model_scene`（PackedScene）和 `model_config`（ModelLookupConfig）。

## 信号（Signals）

| 信号 | 参数 | 触发时机 |
|------|------|---------|
| `model_loaded` | `model: Node3D` | 模型实例化、关键组件缓存完成后 |
| `model_unloaded` | 无 | 旧模型被 `queue_free()` 并清除缓存后 |

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| `model_node` | `Node3D` | 当前加载的模型场景根节点（只读） |
| `skeleton` | `Skeleton3D` | 模型中的骨骼系统，用于挂载武器、摄像机等（只读） |
| `animator` | `AnimationPlayer` | 模型中的动画播放器，用于播放行走/奔跑等动画（只读） |

## 公开方法（Methods）

### `load_model(player_config: PlayerConfig) -> void`

从 `PlayerConfig.model_scene` 实例化模型，挂载到父节点（BasePlayer）下，查找骨骼与动画组件并发射 `model_loaded` 信号。加载新模型前会先调用 `unload_model()` 安全卸载旧模型。

### `unload_model() -> void`

释放当前模型实例（`queue_free()`），清空 `_model_node`、`_skeleton`、`_animator` 缓存，并发射 `model_unloaded` 信号。

### `set_model_vertical_offset(value: float) -> void`

写入模型根节点的 Y 偏移。

### `apply_stance_geometry(stance: float, prone_blend: float) -> void`

根据传入的姿态值、俯卧混合值和移动配置计算模型根节点的 Y 偏移。

### `configure_world_visuals() -> void`

为 AI 模型停用自带相机，并恢复第一人称资源中用于隐藏头部的网格渲染设置。医疗命中调试网格沿用自己的显示状态。

### `find_node_by_names(names: Array, type: String = "") -> Node`

在已加载的模型场景内按候选名称数组进行模糊查找（`find_child`），按数组顺序返回第一个匹配项。可通过 `type` 参数过滤节点类型（如 `"Skeleton3D"`）。

## 依赖关系

- **依赖：**
  - `PlayerConfig` — 提供模型场景路径与模型偏移
  - `ModelLookupConfig` — 提供骨骼节点名称和动画节点名称的查找规则
- **被依赖：**
  - `BasePlayer` — 持有该节点并调用 `load_model()`
  - `PlayerAnimationController` — 通过 `model_manager.animator` 获取动画播放器引用
  - `PlayerRagdollSystem` — 通过外部传入的 `skeleton` / `animator` 使用其缓存结果
  - `IKRig` — 监听 `model_unloaded` 清理 IK，并读取 `animator` 中的握枪手指参考动画

## 注意事项

- 采用"先实例化新模型、验证成功后再卸载旧模型"的顺序，防止新模型失败时玩家变成隐形状态。
- 不要把 `_create_collision_body()` 或姿态碰撞逻辑重新加入本类；模型热重载不应改变物理对象的所有权。
- 缺少 `player_config` 或模型场景时会报告错误。缺少模型查找配置时使用默认配置。
