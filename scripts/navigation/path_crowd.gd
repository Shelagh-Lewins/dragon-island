# Other creatures' personal space, used to penalise routes that squeeze past them.
class_name PathCrowd
extends RefCounted

var start_position := Vector2.ZERO
var positions: Array[Vector2] = []
var clearances: Array[float] = []
var penalty := 0.0

# A segment is blocked when it passes through a creature's personal space
# while moving closer to it.
func blocks_segment(from_position: Vector2, to_position: Vector2) -> bool:
	var segment := to_position - from_position
	var length_squared := segment.length_squared()
	for index in range(positions.size()):
		var creature_position := positions[index]
		var fraction := 0.0
		if length_squared > 0.001:
			fraction = clampf(
				(creature_position - from_position).dot(segment) / length_squared, 0.0, 1.0
			)
		var closest := (from_position + segment * fraction).distance_to(creature_position)
		if closest >= clearances[index]:
			continue
		var outward := from_position - creature_position
		var is_leaving := (
			outward.length_squared() > 0.001
			and length_squared > 0.001
			and segment.normalized().dot(outward.normalized()) > 0.3
			and closest >= outward.length() - 0.5
		)
		if not is_leaving:
			return true
	return false
