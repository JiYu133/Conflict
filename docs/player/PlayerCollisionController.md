# PlayerCollisionController

**文件：** `classes/player/controller/player_collision_controller.gd`

## 职责与组件边界

`PlayerCollisionController` 是 `BasePlayer` 主环境碰撞胶囊 `PlayerCollisionShape` 的唯一所有者。它只知道三项内容：所属 `CharacterBody3D`、`MovementConfig` 和一个返回 `AABB` 的 `Callable`。

它不知道 `StanceController`、`PlayerModelManager`、`HealthSystem`、`BodyHitbox` 或动画名称，也不会直接调用这些组件的方法。

```text
BodyHitbox（HealthSystem 私有节点）
        ↓ HealthSystem 合并骨骼跟随中心点
player-local 核心姿态 AABB 值
        ↓ 注入 Callable
PlayerCollisionController
        ↓ geometry_changed(纯数值信号)
调试 / 测试 / 未来消费者
```

`BasePlayer` 注入 `HealthSystem.get_collision_envelope`，并把当前姿态和俯卧混合值传给碰撞组件。碰撞组件根据移动配置计算备用胶囊的高度和中心点，并管理包络采样时机。

## 3D 动态拟合

旧实现只取 hitbox 的最低/最高 Y，无法知道趴下的人体沿地面占据多长范围。当前流程使用所有 H 键可见 `BodyHitbox` 的骨骼跟随中心形成 3D 核心包络：

1. `BodyHitbox.get_center_in_space()` 读取单个形状在玩家局部空间中的中心点。
2. `HealthSystem.get_collision_envelope()` 合并全部中心点，只返回 `AABB` 值，不暴露节点。
3. 碰撞控制器比较包络 X/Y/Z 三轴长度。
4. 连续稳定数帧后，最长轴成为胶囊主轴。
5. 站立/下蹲通常选择 Y 轴；趴下包络沿 X 或 Z 更长时，同一胶囊自动平放。
6. 对核心 AABB 的八个角点计算到胶囊中轴线段的距离，搜索满足全部角点的半径/高度组合。

环境碰撞不会合并每个医疗 hitbox 的完整形状 AABB。手脚和旋转胶囊的矩形外包角点并不是角色真正占据的实体空间；把这些角点再次强制装进一个总胶囊会把站立碰撞体放大到约 2.75m，并使趴下碰撞体仍超过 1.3m。医疗命中检测继续使用完整形状，环境胶囊只消费中心点形成的骨架核心轮廓，再加统一安全余量。

这里没有 `if prone` 或逐动画碰撞高度表；翻滚、倒地或未来动作只要改变骨骼 hitbox 分布，就会经过同一拟合流程。

医疗 hitbox 不覆盖脚底，因此胶囊的地面接触面固定在站立配置的底边。竖直胶囊使用“固定底边到最高 hitbox”的高度；水平胶囊也以同一底边为锚点，并同时包住 AABB 的上下、左右和前后角点。胶囊旋转时使用“球半径 + 中段在世界 Y 上的投影”计算真实垂直半高，再调整中心 Y；两种方向都不会把 `CharacterBody3D` 瞬间顶起或落下。

`collision_bounds_max_height` 和 `collision_bounds_max_radius` 是正常动画数据的首选保护范围。如果首选范围无法包含输入包络，控制器会扩大搜索范围；完整包围输入的核心姿态优先于静默截断。如果异常包络已经低于配置地面、导致地面锚定在数学上无解，则降级为以包络中心定位的精确胶囊。`contains_envelope(AABB)` 提供只读断言接口，测试会逐角验证实际胶囊。

## 防抖与限速

| 字段 | 作用 |
|---|---|
| `hitbox_driven_collision` | 启用 3D hitbox 中心核心包络；关闭或无包络时使用 fallback |
| `collision_bounds_margin` | 包络三个轴外的通用安全余量 |
| `collision_bounds_follow_speed` | 胶囊高度、半径和水平中心每秒最大变化 |
| `collision_bounds_min_height` / `max_height` | Godot 胶囊下限与正常数据的首选高度上限 |
| `collision_bounds_max_radius` | 正常数据的首选半径上限；无法包围时允许扩大 |
| `collision_axis_switch_ratio` | 新主轴相对当前轴所需的长度优势 |
| `collision_axis_switch_stability_frames` | 主轴候选需连续稳定的物理帧；过滤单帧 T-pose |
| `collision_axis_follow_speed_degrees` | 竖直/水平轴之间的最大旋转速度 |

`CapsuleShape3D` 要求 `height >= 2 × radius`。控制器按扩大/缩小方向选择属性写入顺序，并在每帧限速内同时满足这个约束，避免 Godot 自动改写另一属性造成隐藏跳变。

包络最多以 30 Hz 采样，并使用位置/尺寸 epsilon 缓存。姿态稳定且拟合结果未变化时不会写 `CapsuleShape3D`、旋转或位移，也不会重复发送 `geometry_changed`；这避免每个 bot 在 idle 时持续触发 PhysicsServer 形状更新。

扩大、旋转或横向移动碰撞体之前，控制器用候选胶囊执行 `intersect_shape` 空间查询，并排除角色自身。查询失败时保持当前合法形状，只发送一次 `transition_blocked`。`BasePlayer` 作为组合根把该信号转发为 `StanceController.reject_collision_transition()`，姿态回滚到趴下或原站姿；碰撞组件和姿态组件仍不互相持有。

## Fallback

`apply_stance_geometry(stance, prone_blend)` 根据配置更新备用胶囊。模型尚未加载、hitbox 暂时不存在或自动拟合关闭时，碰撞组件使用这套几何参数。俯卧及其切换期间也使用备用胶囊，离开俯卧后等姿态稳定两帧再恢复包络采样。`set_fallback_height(float)` 和 `set_fallback_geometry(height, center_y)` 可直接提供数值。

## 测试

- `tests/hitbox_driven_collision_check.tscn`：验证医疗系统只发布 AABB、唯一碰撞所有权、八角点包围、未知 3D 包络限速、自动拟合水平胶囊，以及 steady-state 不重复写 physics shape。
- `tests/prone_exit_collision_check.tscn`：验证无 hitbox fallback 在趴下起身时平滑、脚底不漂移，并验证低天花板会拒绝扩张且姿态回滚。
- `tests/live_prone_collision_check.tscn`：运行真实趴下/起身动画，检查竖直→水平→竖直主轴、合理的站/趴垂直尺寸、半径/高度/旋转限速、相机三维单帧位移、角色根节点、空地 clearance 判定和地面接触。
