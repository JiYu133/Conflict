extends RefCounted

## Track the strongest unoccluded pass per shot for local feedback consumers.
const NEAR_PASS_RADIUS := 2.8
const FULL_STRENGTH_DISTANCE := 0.5


static func collect_targets(source: Node, world: World3D, exclude: Array[RID]) -> Array[Dictionary]:
	var targets: Array[Dictionary] = []
	if not is_instance_valid(source) or not source.is_inside_tree():
		return targets
	for node in source.get_tree().get_nodes_in_group(BasePlayer.NEAR_MISS_TARGET_GROUP):
		var player := node as BasePlayer
		if not player or not player.is_alive or player.get_world_3d() != world:
			continue
		if player == source or player.is_ancestor_of(source) or exclude.has(player.get_rid()):
			continue
		targets.append({
			"player_id": player.get_instance_id(),
			"epoch": player.get_near_miss_epoch(),
			"strength": 0.0,
		})
	return targets


static func record_segment(
	targets: Array[Dictionary], space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3,
	hit_player: BasePlayer
) -> void:
	if targets.is_empty():
		return
	var segment := to - from
	var length_squared := segment.length_squared()
	for i in range(targets.size() - 1, -1, -1):
		var target := targets[i]
		var player := _get_target_player(target)
		if not player or player == hit_player:
			targets.remove_at(i)
			continue
		if length_squared <= 0.00000001 or target["strength"] >= 1.0:
			continue

		# Use the posture capsule, including its axis when the player is prone.
		var center := player.global_position + Vector3.UP * 0.9
		var half_axis := Vector3.ZERO
		if player.collision_controller:
			var shape := player.collision_controller.get_collision_shape()
			if is_instance_valid(shape) and shape.shape is CapsuleShape3D:
				var capsule := shape.shape as CapsuleShape3D
				center = shape.global_position
				half_axis = shape.global_basis.y * maxf(capsule.height * 0.5 - capsule.radius, 0.0)
		var path_point := from + segment * clampf((center - from).dot(segment) / length_squared, 0.0, 1.0)
		var body_point := center
		var broad_radius := NEAR_PASS_RADIUS + half_axis.length()
		if center.distance_squared_to(path_point) >= broad_radius * broad_radius:
			continue
		if not half_axis.is_zero_approx():
			var closest := Geometry3D.get_closest_points_between_segments(from, to, center - half_axis, center + half_axis)
			path_point = closest[0]
			body_point = closest[1]
		# A segment merely ending or starting nearby is not a pass. Check that
		# it actually reached the point abreast of the player before any impact.
		var projection := (body_point - from).dot(segment) / length_squared
		if projection < 0.0 or projection >= 1.0:
			continue
		var distance := body_point.distance_to(path_point)
		if distance >= NEAR_PASS_RADIUS:
			continue
		var strength := 1.0 - smoothstep(FULL_STRENGTH_DISTANCE, NEAR_PASS_RADIUS, distance)
		if strength <= target["strength"]:
			continue
		if not body_point.is_equal_approx(path_point):
			# The endpoint lies inside the target's movement capsule; only
			# intervening bodies can provide cover, never the target itself.
			var cover_query := PhysicsRayQueryParameters3D.create(
				path_point, body_point, PhysicsLayers.BODY_OBSTRUCTION, [player.get_rid()])
			cover_query.hit_from_inside = true
			if _is_occluded(space, cover_query, player):
				continue
		target["strength"] = strength


static func _is_occluded(space: PhysicsDirectSpaceState3D, query: PhysicsRayQueryParameters3D, player: BasePlayer) -> bool:
	var exclude := query.exclude
	while true:
		var hit := space.intersect_ray(query)
		if hit.is_empty():
			return false
		var collider := hit.get("collider") as Node
		if not collider or not player.is_ancestor_of(collider):
			return true
		# An unconscious player may still own active simulated bones.
		exclude.append(hit["rid"])
		query.exclude = exclude
	return false


static func finish_shot(targets: Array[Dictionary]) -> void:
	for target in targets:
		var player := _get_target_player(target) if target["strength"] > 0.0 else null
		if player:
			player.notify_near_miss(target["strength"])
	targets.clear()


static func _get_target_player(target: Dictionary) -> BasePlayer:
	var player := instance_from_id(target["player_id"]) as BasePlayer
	if player and player.is_inside_tree() and player.is_alive and player.get_near_miss_epoch() == target["epoch"]:
		return player
	return null
