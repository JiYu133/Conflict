extends Control

const SPINNER_COLOR := Color(0.9, 0.92, 0.95, 0.9)
const SPINNER_RADIUS := 10.0

var _rotation := 0.0


func _process(delta: float) -> void:
	_rotation = wrapf(_rotation + delta * TAU * 0.8, 0.0, TAU)
	queue_redraw()


func _draw() -> void:
	draw_arc(
		size * 0.5,
		SPINNER_RADIUS,
		_rotation,
		_rotation + TAU * 0.72,
		32,
		SPINNER_COLOR,
		2.0,
		true
	)
