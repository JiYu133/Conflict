extends SceneTree

func _init() -> void:
	for config: AnatomyConfig in [AnatomyConfig.create_default(), load("res://assets/config/medic/anatomy_config_default.tres")]:
		var hearts := config.get_structures_for_bone("mixamorig_Spine2").filter(func(s): return s.structure_id == &"heart")
		assert(hearts.size() == 1)
		var heart: AnatomyStructure = hearts[0]
		assert(heart.start_point == Vector3.ZERO and heart.end_point == Vector3.ZERO)
		assert(is_equal_approx(heart.radius, 0.055))
		for x: float in [0.0, 0.12]:
			var hits := AnatomySolver.solve_channel(Vector3(x, 0, 0.18), Vector3.FORWARD, 500.0, hearts, config, RandomNumberGenerator.new())
			assert(hits.size() == (1 if x == 0 else 0))
		var moved := config.duplicate() as AnatomyConfig
		var scene := config.heart_template.instantiate()
		scene.get_node("Heart").position = Vector3.RIGHT * 0.08
		moved.heart_template = PackedScene.new()
		assert(moved.heart_template.pack(scene) == OK)
		scene.free()
		var shifted := moved.get_structures_for_bone("mixamorig_Spine2").filter(func(s): return s.structure_id == &"heart")
		assert(shifted[0].start_point == Vector3.RIGHT * 0.08)
		assert(heart.start_point == Vector3.ZERO)
	print("HEART PASS")
	quit()
