# CameraConfig

**文件路径：** `classes/player/config/camera_config.gd`  
**继承自：** `Resource`

## 功能概述

第一人称摄像机配置资源。通过 `PlayerConfig.camera_config` 引用，包含视角、镜头后坐弹簧、头部位置稳定与镜头偏移参数。

## 配置参数（@export var）

### 视角控制

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `fov` | `float` | `90.0` | 第一人称视野角度（度） |
| `mouse_sensitivity` | `float` | `0.003` | 鼠标灵敏度（弧度/像素），约为中低灵敏度 |
| `max_vertical_angle` | `float` | `1.4` | 垂直视角最大角度（弧度），≈ 80° |

### 武器晃动（sway）

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `sway_enabled` | `bool` | `true` | 是否启用武器晃动；**关闭后 `weapon_lag_enabled` 也同时失效**（见注意事项） |
| `sway_look_amount` | `float` | `0.005` | 鼠标横向（左右）驱动的武器横滚晃动量（弧度） |
| `sway_look_amount_pitch` | `float` | `0.005` | 鼠标纵向（上下）驱动的武器俯仰晃动量（弧度） |
| `sway_move_amount` | `float` | `0.06` | 移动时武器偏移基础量（m），与缩放系数相乘得实际偏移 |
| `sway_move_scale_horizontal` | `float` | `0.01` | 横向移动偏移缩放系数；实际偏移 = `local_vel.x × sway_move_amount × scale` |
| `sway_move_scale_vertical` | `float` | `0.005` | 纵向移动偏移缩放系数；**空中时 local_vel.y 非零，会产生额外偏移，与落地冲击叠加** |
| `sway_speed` | `float` | `6.0` | 武器晃动归位的 lerp 速度 |

### 转动延迟（weapon lag）

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `weapon_lag_enabled` | `bool` | `true` | 是否启用转动延迟；仅在 `sway_enabled = true` 时生效 |
| `weapon_lag_scale` | `float` | `0.0015` | 鼠标移动量转换为滞后角度的系数（弧度/像素/弧度-灵敏度）；会随 `mouse_sensitivity` 变化而线性缩放 |
| `weapon_lag_max` | `float` | `0.12` | 最大滞后角度（弧度），≈ 7°；**实际可见峰值低于此值**，因为同帧内会执行 lerp 归零（见注意事项） |
| `weapon_lag_return_speed` | `float` | `6.0` | 滞后复位速度（lerp speed），值越大复位越快、延迟感越弱 |

### 落地冲击（land impact）

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `land_impact_enabled` | `bool` | `true` | 是否启用落地冲击效果 |
| `land_impact_impulse` | `float` | `0.04` | 落地时位置弹簧初速度（m/s） |
| `land_impact_stiffness` | `float` | `180.0` | 落地位置弹簧刚度；临界阻尼 ≈ `2 × sqrt(stiffness)` ≈ 26.8 |
| `land_impact_damping` | `float` | `24.0` | 落地位置弹簧阻尼，接近临界阻尼，回弹一次即止 |
| `jump_lift_impulse` | `float` | `0.02` | 起跳时摄像机上抬初速度（m/s） |
| `land_pitch_impulse` | `float` | `0.06` | 落地时 pitch 弹簧前点冲量（弧度/s） |
| `land_pitch_stiffness` | `float` | `200.0` | pitch 弹簧刚度；临界阻尼 ≈ 28.3 |
| `land_pitch_damping` | `float` | `26.0` | pitch 弹簧阻尼，接近临界阻尼 |
| `jump_pitch_impulse` | `float` | `0.025` | 起跳时 pitch 弹簧后仰冲量（弧度/s） |
| `land_impact_velocity_scale` | `float` | `0.12` | 落地冲击按下落速度缩放系数；设为 0 则固定幅度，不随坠落高度变化 |

### 呼吸晃动（breathe）

| 字段 | 类型 | 默认值 | 说明 |
|------|------|--------|------|
| `breathe_enabled` | `bool` | `false` | 是否启用呼吸效果，默认关闭 |
| `breathe_frequency` | `float` | `0.3` | 呼吸频率（Hz），约 18 次/分钟 |
| `breathe_amplitude_vertical` | `float` | `0.004` | 呼吸垂直振幅（m） |
| `breathe_amplitude_horizontal` | `float` | `0.0015` | 呼吸水平漂移振幅（m） |
| `breathe_max_speed` | `float` | `0.5` | 超过此速度（m/s）时呼吸效果完全淡出 |

## 依赖关系

- **依赖：** 无（纯数据资源）
- **被依赖：** `PlayerConfig`（通过 `camera_config` 字段引用）、`PlayerCameraController`（初始化时读取）

## 注意事项

- **`sway_enabled = false` 会同时屏蔽 `weapon_lag_enabled`。** 两者共用同一个早返路径，关闭 sway 后 weapon lag 的积累逻辑不会执行，即使单独开启 `weapon_lag_enabled` 也无效果。

- **`weapon_lag_max` 是上限而非稳态值。** 同一帧内代码先累积再 lerp 归零，导致可见的峰值约为 `weapon_lag_max × (1 − lag_t)`，持续快速转动时稳态值低于上限。调大 `weapon_lag_max` 或调小 `weapon_lag_return_speed` 均可增强可见效果。

- **落地弹簧的临界阻尼公式：** `2 × sqrt(stiffness)`。位置弹簧临界值约 26.8，pitch 弹簧约 28.3；当前默认值均略低于临界，效果为回弹一次即止。超过临界阻尼后弹簧变为过阻尼（缓慢爬回），失去弹性手感。

- **弹簧参数在 `initialize()` 时写入，运行时修改 CameraConfig 不会自动同步。** 需手动赋值 `_land_spring.stiffness` 等属性才能热更新。
