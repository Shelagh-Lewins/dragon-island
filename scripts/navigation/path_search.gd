class_name PathSearch
extends RefCounted

# A* over the navigation grid that can be paused and resumed, so long searches
# can be spread across frames.

var grid: NavigationGrid
var start: Vector2i
var goal: Vector2i
var physical_radius: float
var crowd: PathCrowd
var allowed_start_cell := NavigationGrid.NO_CELL
var frontier := NavigationGrid.CellHeap.new()
var previous: Dictionary = {}
var costs: Dictionary = {}
var visited: Dictionary = {}
var goal_screen := Vector2.ZERO
var finished := false
var found := false


func _init(
	grid_value: NavigationGrid,
	start_cell: Vector2i,
	goal_cell: Vector2i,
	radius: float,
	crowd_value: PathCrowd = null
) -> void:
	grid = grid_value
	start = start_cell
	goal = goal_cell
	physical_radius = radius
	crowd = crowd_value
	if start == goal or not grid.is_walkable(goal):
		finished = true
		return
	goal_screen = grid.cell_to_screen(goal)
	frontier.push(start, 0.0)
	previous[start] = NavigationGrid.NO_CELL
	costs[start] = 0.0
	# Only a blocking object (such as a Gate) under the start needs exempting.
	allowed_start_cell = start if not grid.is_walkable(start) else NavigationGrid.NO_CELL


# Expands cells until the time budget is spent (0 = no limit). Returns true when done.
func run(budget_usec: int = 0) -> bool:
	var started := Time.get_ticks_usec()
	var expanded := 0
	while not finished:
		if frontier.is_empty():
			finished = true
			break
		var current := frontier.pop()
		if visited.has(current):
			continue
		visited[current] = true
		if current == goal:
			found = true
			finished = true
			break
		expand(current)
		expanded += 1
		if budget_usec > 0 and expanded % 16 == 0:
			if Time.get_ticks_usec() - started >= budget_usec:
				break
	return finished


func expand(current: Vector2i) -> void:
	for offset in NavigationGrid.PATH_DIRECTIONS:
		var next_cell: Vector2i = current + offset
		if (
			not grid.can_traverse(current, next_cell, physical_radius, allowed_start_cell)
			or visited.has(next_cell)
		):
			continue
		var edge_cost := grid.cell_to_screen(current).distance_to(grid.cell_to_screen(next_cell))
		if grid.is_water(next_cell):
			edge_cost *= NavigationGrid.WATER_PATH_COST
		var new_cost := float(costs[current]) + edge_cost
		if crowd != null and crowd.blocks_segment(
			crowd.start_position if current == start else grid.cell_to_screen(current),
			grid.cell_to_screen(next_cell)
		):
			new_cost += crowd.penalty
		if new_cost >= float(costs.get(next_cell, 1.0e20)):
			continue
		costs[next_cell] = new_cost
		previous[next_cell] = current
		frontier.push(next_cell, new_cost + goal_screen.distance_to(grid.cell_to_screen(next_cell)))


func cell_route() -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	if not found:
		return result
	var cursor := goal
	while cursor != start:
		result.push_front(cursor)
		cursor = previous[cursor]
	return result
