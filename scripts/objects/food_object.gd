@tool
class_name FoodObject
extends Node2D

# A small, non-blocking food item. It sits at any free position on open ground, like a creature.
@export var definition: FoodDefinition

var cell := Vector2i(-1, -1)
var spread_remaining := 0.0
var inspected := false


func reset_spread_timer() -> void:
	if definition == null:
		return
	spread_remaining = randf_range(
		minf(definition.spread_seconds_min, definition.spread_seconds_max),
		maxf(definition.spread_seconds_min, definition.spread_seconds_max)
	)


func _draw() -> void:
	if inspected:
		draw_arc(Vector2(0.0, -5.0), 10.0, 0.0, TAU, 24, Color("f1dfbd"), 1.5)
	draw_rect(Rect2(-1.5, -5.0, 3.0, 5.0), Color("e8dcc0"))
	var cap := PackedVector2Array()
	for step in range(0, 13):
		var angle := PI + PI * step / 12.0
		cap.append(Vector2(cos(angle) * 5.5, sin(angle) * 4.5 - 5.0))
	draw_colored_polygon(cap, Color("c4553d"))
	draw_circle(Vector2(-2.0, -7.5), 0.9, Color("f6eedc"))
	draw_circle(Vector2(1.5, -8.5), 0.8, Color("f6eedc"))
