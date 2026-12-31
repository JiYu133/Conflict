class_name EncounterZone
extends Area3D

@export var radius: float = 8.0

func _ready() -> void:
	collision_layer = PhysicsLayers.NONE
	collision_mask = PhysicsLayers.PLAYER_BODY
	monitoring = true
	monitorable = false
	_rebuild_shape()

func set_radius(value: float) -> void:
	radius = maxf(value, 0.1)
	_rebuild_shape()

## Living ragdolls use a point on their simulated body instead of a capsule overlap.
func contains_world_point(point: Vector3) -> bool:
	if not is_inside_tree() or not monitoring or not point.is_finite():
		return false
	var shape_node := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if not shape_node or shape_node.disabled:
		return false
	var sphere := shape_node.shape as SphereShape3D
	return sphere != null and shape_node.to_local(point).length_squared() <= sphere.radius * sphere.radius

func _rebuild_shape() -> void:
	if not is_inside_tree():
		return
	var shape_node := get_node_or_null("CollisionShape3D") as CollisionShape3D
	if not shape_node:
		shape_node = CollisionShape3D.new()
		shape_node.name = "CollisionShape3D"
		add_child(shape_node)
	var sphere := SphereShape3D.new()
	sphere.radius = radius
	shape_node.shape = sphere

