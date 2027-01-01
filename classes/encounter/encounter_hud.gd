class_name EncounterHUD
extends CanvasLayer

var controller: EncounterController
var label: Label
var result_label: Label
var _player: BasePlayer
var _objective_panel: ColorRect
var _end_match_label: Label
var _result_blackout: ColorRect
var _end_match_key_label: String

func initialize(new_controller: EncounterController, new_player: BasePlayer, end_match_key_label: String = "G") -> void:
	controller = new_controller
	_player = new_player
	_end_match_key_label = end_match_key_label
	_build_ui()
	controller.match_finished.connect(_on_match_finished)

func _process(_delta: float) -> void:
	if not controller or not label:
		return
	var state := controller.get_match_state()
	var finished := state >= EncounterRules.MatchState.MATCH_SUCCESS
	_objective_panel.visible = not finished and not _is_unconscious()
	_end_match_label.visible = not finished and controller.can_end_match()
	if _end_match_label.visible:
		_end_match_label.text = "Hold %s for %.0f seconds to end the match\n%.1f / %.0f seconds" % [
			_end_match_key_label, EncounterRules.END_MATCH_HOLD_DURATION,
			controller.get_end_match_progress(), EncounterRules.END_MATCH_HOLD_DURATION,
		]
	if not _objective_panel.visible:
		return
	var objective := controller.get_objective_state()
	var state_name := String(EncounterRules.MatchState.keys()[state])
	var faction_name := "None"
	if int(objective.control_faction) == BasePlayer.Faction.RU:
		faction_name = "RU"
	elif int(objective.control_faction) == BasePlayer.Faction.UA:
		faction_name = "UA"
	var remaining := controller.get_remaining_time()
	var extraction_name := "CLOSED"
	if state == EncounterRules.MatchState.EXTRACTION_OPEN:
		extraction_name = "OPEN  %.1f / %.0f sec" % [controller.get_local_extraction_progress(), controller.config.extraction_duration]
	label.text = "ENCOUNTER | %s\nOBJECTIVE  %s %.0f / %.0f sec\nCONTROL  %s\nTIME  %s\nEXTRACTION  %s" % [
		state_name, EncounterRules.ObjectiveState.keys()[int(objective.state)],
		float(objective.progress), controller.config.objective_control_duration,
		faction_name, _format_time(remaining), extraction_name,
	]

func _build_ui() -> void:
	layer = 11 # Gameplay HUD stays below the medical blackout and pause menu.
	_objective_panel = ColorRect.new()
	_objective_panel.position = Vector2(24.0, 24.0)
	_objective_panel.size = Vector2(350.0, 150.0)
	_objective_panel.color = Color(0.02, 0.03, 0.04, 0.78)
	_objective_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_objective_panel.hide()
	add_child(_objective_panel)
	label = Label.new()
	label.position = Vector2(14.0, 10.0)
	label.add_theme_font_size_override("font_size", 16)
	_objective_panel.add_child(label)

	var overlay := CanvasLayer.new()
	overlay.name = "EncounterOutcomeOverlay"
	overlay.layer = 14
	add_child(overlay)
	_result_blackout = ColorRect.new()
	_result_blackout.color = Color.BLACK
	_result_blackout.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_result_blackout.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_result_blackout.hide()
	overlay.add_child(_result_blackout)
	_end_match_label = Label.new()
	_end_match_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_end_match_label.anchor_right = 1.0
	_end_match_label.anchor_top = 0.70
	_end_match_label.anchor_bottom = 0.70
	_end_match_label.add_theme_font_size_override("font_size", 18)
	_end_match_label.hide()
	overlay.add_child(_end_match_label)
	result_label = Label.new()
	result_label.position = Vector2(24.0, 24.0)
	result_label.add_theme_font_size_override("font_size", 26)
	result_label.add_theme_color_override("font_shadow_color", Color.BLACK)
	result_label.add_theme_constant_override("shadow_offset_y", 2)
	overlay.add_child(result_label)

func _on_match_finished(result: Dictionary) -> void:
	_objective_panel.hide()
	_end_match_label.hide()
	_result_blackout.visible = _is_unconscious()
	var lines := PackedStringArray()
	lines.append("Mission completed" if result.mission_completed else "Mission incomplete")
	if result.local_actor_id != 0:
		if result.local_extracted:
			lines.append("You survived and evacuated as a casualty" if result.local_extracted_as_casualty else "You survived and evacuated")
		elif result.local_alive:
			lines.append("You ended the match alive in the field\nEvacuation incomplete")
		else:
			lines.append("You died in the field\nEvacuation incomplete")
	lines.append("Team evacuated  %d" % result.extracted)
	lines.append("Esc  Pause menu")
	result_label.text = "\n".join(lines)

func _is_unconscious() -> bool:
	return is_instance_valid(_player) and _player.get_rescue_status() == BasePlayer.RescueStatus.UNCONSCIOUS

func _format_time(value: float) -> String:
	return "%02d:%02d" % [int(value) / 60, int(value) % 60]
