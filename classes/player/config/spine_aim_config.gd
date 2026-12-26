class_name SpineAimConfig
extends Resource

## 正常瞄准时分摊视角旋转的脊柱/颈部骨骼。
## 这些骨骼会影响持枪上半身，因此自由观察偏移不会使用这组骨骼。
@export var bone_names: Array[String] = [
	"mixamorig_Spine",
	"mixamorig_Spine1",
	"mixamorig_Spine2",
	"mixamorig_Neck",
]

## 与 bone_names 一一对应的正常瞄准旋转权重，运行时会自动归一化。
@export var bone_weights: Array[float] = [0.16, 0.24, 0.34, 0.26]

## 自由观察时只旋转这些骨骼，默认只使用头部，避免改变枪械方向。
## 名称不存在的骨骼会被自动跳过。
@export var free_look_bone_names: Array[String] = ["mixamorig_Head"]

## 与 free_look_bone_names 一一对应的自由观察权重。
@export var free_look_bone_weights: Array[float] = [1.0]

## 用于校准模型头骨前向轴的骨骼名称。
@export var head_bone_name: String = "mixamorig_Head"

## 抬头和低头的最大角度。
@export_range(0.0, 89.0, 0.5) var max_look_up_degrees: float = 55.0
## 脊柱可分摊的最大低头角度（度）。
@export_range(0.0, 89.0, 0.5) var max_look_down_degrees: float = 45.0

## 正常瞄准时分摊给脊柱的最大水平偏转（度）。
@export_range(0.0, 180.0, 0.5) var max_look_yaw_degrees: float = 90.0
## 本地角色在地面移动时分摊给脊柱的最大水平偏转（度）。
@export_range(0.0, 90.0, 0.5) var moving_max_look_yaw_degrees: float = 40.0

## 头部水平限幅的参考骨骼，建议使用上胸，未找到时使用头部的父骨骼。
@export var head_yaw_reference_bone_name: String = "mixamorig_Spine2"
## 枪口与 ADS 对齐后，头部相对参考骨骼的单侧水平偏转上限（度）。
@export_range(0.0, 90.0, 0.5) var max_head_yaw_degrees: float = 28.0
## 加入自由观察偏移后，头部相对参考骨骼的单侧水平偏转上限（度）。
@export_range(0.0, 90.0, 0.5) var max_free_look_head_yaw_degrees: float = 65.0

## 脊柱追随视角的速度；越大响应越快。
@export_range(0.0, 30.0, 0.1) var response_speed: float = 14.0

## 总体旋转强度。用于保留一部分原始动画姿态。
@export_range(0.0, 1.0, 0.01) var influence: float = 1.0

@export_group("ADS 肩颈姿态")
@export var ads_chest_bone_name: String = "mixamorig_Spine2"
@export var ads_shoulder_bone_name: String = "mixamorig_RightShoulder"
## 上身前倾和持枪侧肩部抬起的角度（度）。
@export_range(0.0, 12.0, 0.1) var ads_chest_lean_degrees: float = 3.0
@export_range(0.0, 15.0, 0.1) var ads_shoulder_raise_degrees: float = 6.0
## 头部沿水平瞄准坐标的右、上、后方向移动的距离（米）。
@export var ads_head_offset: Vector3 = Vector3(0.025, -0.024, -0.028)
