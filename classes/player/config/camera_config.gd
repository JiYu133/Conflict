class_name CameraConfig
extends Resource

# ============================================================
# 摄像机配置资源
# 功能：定义第一人称摄像机的全部视角与弹簧稳定器参数。
# 用法：在 Godot 编辑器中创建 .tres 资源，填入具体数值，
#       赋值给 PlayerConfig.camera_config，
#       由 PlayerCameraController 在初始化时读取。
# ============================================================

# 视角控制 ─────────────────────────────────────────────────
@export_group("视角控制")
## 第一人称视野角度（度）/ Field of view in degrees
@export var fov: float = 90.0
## 第一人称近裁剪面（米）。ADS 时眼睛离机匣只有 1~2 cm，默认 0.05 会把机匣切开、露出模型内部。
## Near clip plane in meters; ADS puts the eye ~2 cm above the receiver.
@export_range(0.001, 0.1, 0.001) var near_plane: float = 0.01
## 鼠标灵敏度（弧度/像素），约 0.003 ≈ 中低灵敏度 / Mouse sensitivity in rad/px
@export var mouse_sensitivity: float = 0.003
## 垂直视角最大角度（弧度），1.4 ≈ 80° / Max vertical look angle in radians
@export var max_vertical_angle: float = 1.4

@export_group("武器后坐镜头")
## Visual-only pitch recoil spring. This does not modify the look controller.
@export var recoil_pitch_stiffness: float = 180.0
@export var recoil_pitch_damping: float = 24.0
@export var recoil_yaw_stiffness: float = 220.0
@export var recoil_yaw_damping: float = 28.0
@export_range(0.0, 1.5, 0.001) var recoil_max_pitch_rad: float = 0.18
@export_range(0.0, 1.5, 0.001) var recoil_max_yaw_rad: float = 0.10
## 肩部受力传给镜头的轻微横滚。倍率的符号控制横滚方向。
@export_range(-1.0, 1.0, 0.01) var recoil_roll_gain: float = 0.35
@export_range(0.0, 1.0, 0.01) var recoil_max_roll_degrees: float = 0.35
## 每单位后坐线冲量带给镜头的初速度。默认产生毫米级身体震动。
@export_range(0.0, 0.2, 0.005) var recoil_body_impulse_gain: float = 0.055
## 身体震动的最大后移（米）。
@export_range(0.0, 0.03, 0.001) var recoil_body_max_distance: float = 0.008
## Deprecated compatibility field. ADS never changes recoil recovery.
@export_storage var recoil_ads_stiffness_multiplier: float = 2.0

# 弹簧稳定器 ─────────────────────────────────────────────
@export_group("弹簧稳定器")

## 水平（X/Z）弹簧刚度，越大跟踪越快（推荐 300-1000）/ Horizontal spring stiffness
@export var spring_stiffness_h: float = 500.0
## 水平弹簧阻尼（推荐 30-60）/ Horizontal spring damping
@export var spring_damping_h: float = 40.0
## 垂直（Y）弹簧刚度，越小越平滑（推荐 60-200）/ Vertical spring stiffness
@export var spring_stiffness_v: float = 120.0
## 垂直弹簧阻尼（推荐 15-30）/ Vertical spring damping
@export var spring_damping_v: float = 20.0
## ADS 时弹簧刚度倍率（>1 = 瞄准时更硬，晃动更少）/ Stiffness multiplier when ADS
@export var ads_stiffness_multiplier: float = 2.0

# 头显偏移 ─────────────────────────────────────────────
@export_group("头显偏移")
## 头部位置偏移（局部坐标），靠前可减少贴脸感 / Head position offset in local space
@export var head_offset: Vector3 = Vector3(0.07, 0.1, -0.15)
## 布娃娃死亡时摄像机在头骨骼局部空间的偏移，把镜头从骨骼关节移到眼睛位置
@export var ragdoll_eye_offset: Vector3 = Vector3(0.0, 0.06, 0.08)
