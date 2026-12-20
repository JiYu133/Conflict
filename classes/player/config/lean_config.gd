class_name LeanConfig
extends Resource

## 左右各自的最大侧倾角。
@export_range(0.0, 60.0, 0.5, "suffix:°") var max_angle_degrees: float = 20.0
## 按住 Q/E 时侧倾每秒最多变化多少度。
@export_range(1.0, 360.0, 1.0, "suffix:°/s") var lean_speed_degrees: float = 90.0
## 按住 Alt 时 Q/E 调整角度的速度倍率。
@export_range(0.05, 1.0, 0.01) var locked_speed_multiplier: float = 0.30
## 松键或被冲刺打断时的最大回正速度。
@export_range(1.0, 360.0, 1.0, "suffix:°/s") var return_speed_degrees: float = 110.0
## 接近目标角度时的缓动响应，值越大收敛越快。
@export_range(1.0, 80.0, 0.5) var angular_response: float = 20.0

@export_group("连续探头惩罚")
## 在此时间内重新探头或切换方向会累积惩罚。设为 0 可关闭。
@export_range(0.0, 2.0, 0.01, "suffix:s") var repeat_window: float = 0.45
## 每次连续操作累积的惩罚，最大累计值为 1。
@export_range(0.0, 1.0, 0.01) var repeat_penalty: float = 0.38
## 满惩罚时的速度倍率。回正速度独立。
@export_range(0.05, 1.0, 0.01) var minimum_speed_multiplier: float = 0.35
## 满惩罚在没有继续累积时恢复所需的时间。
@export_range(0.05, 5.0, 0.01, "suffix:s") var recovery_time: float = 1.2
