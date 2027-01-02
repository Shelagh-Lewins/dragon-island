@tool
class_name LairObject
extends Node2D

# A non-blocking resting place. It belongs to no creature: any creature of a matching type
# can claim it while it is free, and it fades when nobody uses it for a while.
const FADE_FRACTION := 0.25

@export var definition: LairDefinition

var cell := Vector2i(-1, -1)
var occupant: CreatureToken
var vacant_seconds := 0.0
var inspected := false


func is_free_for(token: CreatureToken) -> bool:
	return (
		occupant == null
		or not is_instance_valid(occupant)
		or occupant.is_dead
		or occupant == token
	)


func fade_alpha() -> float:
	if definition == null:
		return 1.0
	var fade_length := definition.fade_seconds * FADE_FRACTION
	return clampf((definition.fade_seconds - vacant_seconds) / fade_length, 0.0, 1.0)


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	if definition == null:
		return
	var alpha := fade_alpha()
	var radius := definition.size_m * (NavigationGrid.TILE_WIDTH / 2.0) * 0.5
	var points := PackedVector2Array()
	for step in range(20):
		var angle := TAU * step / 20.0
		points.append(Vector2(cos(angle) * radius * 1.2, sin(angle) * radius * 0.6))
	var base := definition.color
	draw_colored_polygon(points, Color(base.darkened(0.45), alpha))
	var inner := PackedVector2Array()
	for point in points:
		inner.append(point * 0.7)
	draw_colored_polygon(inner, Color(base, alpha))
	if inspected:
		var ring := points.duplicate()
		ring.append(points[0])
		draw_polyline(ring, Color("f1dfbd"), 1.5)
