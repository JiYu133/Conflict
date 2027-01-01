# WeaponObstructionDetector

**文件路径：** `classes/weapon/weapon_obstruction_detector.gd`
**继承自：** `Node`

## 功能概述

武器遮挡探测器。每个物理帧从注入的眼位向实时枪口方向进行球体扫掠，并排除玩家与武器子树中的碰撞体。探测器发出 `obstruction_changed(weight)`；`BasePlayer` 将权重交给 `WeaponPresentationController`，由后者平滑改变持枪姿态。原始探测权重或平滑姿态权重达到配置阈值时，玩家开火门禁会拒绝击发。

该组件只负责物理空间探测，不直接修改武器变换。姿态反馈与禁射门禁由玩家装配层和持枪表现控制器接线。

## 初始化

### `initialize(body: Node3D, eye_provider: Callable, muzzle_provider: Callable, radius_provider: Callable) -> void`

注入进行物理查询的玩家节点，以及提供眼位、枪口数据和探测半径的回调。枪口回调为空或必要依赖不可用时，本帧不会报告遮挡；缺少必要探测依赖会记录一次调试信息。

## 信号（Signals）

无。

## 公开属性（Properties）

| 属性 | 类型 | 说明 |
|------|------|------|
| `obstruction_changed` | `weight: float` | 每次探测后发出 0–1 的遮挡权重 |
| `_weight` | `float` | 最近一次探测得到的 0–1 遮挡权重 |

## 公开方法（Methods）

### `initialize(body: Node3D, eye_provider: Callable, muzzle_provider: Callable, radius_provider: Callable) -> void`

见"初始化"章节。

## 内部逻辑说明

每个物理帧调用 `refresh()`：

1. 通过回调取得眼位、枪口位置/方向/有效长度及球体半径。
2. 先检查探测球起点是否重叠，再沿枪口方向执行 `PhysicsServer3D` 球体扫掠；碰撞层使用 `PhysicsLayers.WEAPON_OBSTRUCTION`。
3. 根据扫掠可行比例换算 0–1 权重并发出 `obstruction_changed`。
4. `BasePlayer` 将权重传给 `WeaponPresentationController`；持枪控制器负责平滑姿态和 fire gate 阈值。

## 依赖关系

- **依赖：** `Node3D`（物理空间与碰撞排除）、眼位/枪口/半径提供器、`PhysicsLayers`
- **被依赖：** `BasePlayer`（装配探测回调、姿态目标及开火门禁）

## 注意事项

- 探测扫掠排除玩家自身及其子树中的 `CollisionObject3D`；其他未排除的动态物体也会产生遮挡。
- 探测器只发布原始权重；平滑速度、姿态偏移、扫掠半径和禁射阈值由 `WeaponPresentationConfig` 配置。
- 探测依赖不可用时以零权重回退，当前实现会记录一次调试信息；不要把“没有探测结果”误解为已验证无遮挡。
