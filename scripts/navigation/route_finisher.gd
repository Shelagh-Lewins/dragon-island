class_name RouteFinisher
extends RefCounted

# Turns a finished PathSearch into smoothed waypoints, in small steps so the work
# can be spread across frames. The simplified route is tried first, then the raw
# cell route as a fallback.

var grid: NavigationGrid
var search: PathSearch
var start_position: Vector2
var target_position: Vector2
var radius: float
var routes: Array = []
var route_index := 0
var raw_points: Array[Vector2] = []
var pulled: Array[Vector2] = []
var anchor_index := 0
var preparing_route := true
var waypoints: Array[Vector2] = []
var finished := false


func _init(
	grid_value: NavigationGrid, finished_search: PathSearch, from_position: Vector2, target: Vector2, radius_value: float
) -> void:
	grid = grid_value
	search = finished_search
	start_position = from_position
	target_position = target
	radius = radius_value
	var cell_route := search.cell_route()
	if cell_route.is_empty():
		finished = true
		return
	var simplified := grid.simplify_path(
		search.start, cell_route, radius, search.allowed_start_cell, search.crowd
	)
	routes = [simplified, cell_route]


# Returns true when `waypoints` is final (empty if no safe route exists).
func run(budget_usec: int) -> bool:
	var started := Time.get_ticks_usec()
	while not finished:
		var route: Array[Vector2i] = routes[route_index]
		if preparing_route:
			raw_points = grid.raw_route_points(start_position, route, target_position)
			pulled = [raw_points[0]]
			anchor_index = 0
			preparing_route = false
		while anchor_index < raw_points.size() - 1:
			anchor_index = grid.pull_string_leg(raw_points, pulled, anchor_index, radius, search.crowd)
			if budget_usec > 0 and Time.get_ticks_usec() - started >= budget_usec:
				return false
		var smoothed := grid.round_pulled_route(start_position, route, pulled, radius)
		if not smoothed.is_empty():
			smoothed[-1] = target_position
			waypoints = smoothed
			finished = true
		else:
			route_index += 1
			preparing_route = true
			if route_index >= routes.size():
				finished = true
		if budget_usec > 0 and Time.get_ticks_usec() - started >= budget_usec:
			return finished
	return true
