# Terrain-level navigation: walkability and clearance queries, grid A*, and
# route smoothing. It knows nothing about creatures beyond their radius.
class_name NavigationGrid
extends RefCounted

const TILE_WIDTH := 72.0
const TILE_HEIGHT := 36.0
const NO_CELL := Vector2i(-1, -1)
const MAX_MOVEMENT_STEP := 4.0
# Longest cell-to-cell edge; clearance is measured out to this distance.
const CLEARANCE_CAP := TILE_WIDTH
const CLEARANCE_SCAN_CELLS := 4
# Creatures at least this large use the exact sampled check only.
const FAST_CLEARANCE_MAX_RADIUS := TILE_HEIGHT
const CORNER_BLEND_RADII: Array[float] = [200.0, 120.0, 72.0, 40.0, 24.0, 12.0]
# Longest shortcut tried along a route, in route points; bounds smoothing cost on long routes.
const ROUTE_SHORTCUT_WINDOW := 24
const PATH_DIRECTIONS := [
	Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN,
	Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1),
]

var map_origin := Vector2i.ZERO
var map_width := 0
var map_height := 0
# Callable() -> Vector2: size of the view the map is centred in.
var view_size_provider: Callable
var cached_view_size := Vector2.ZERO
# Callable(cell: Vector2i) -> bool: terrain alone allows walking here.
var terrain_walkable: Callable
# Callable(cell: Vector2i) -> bool: the cell is water, which only swimmers can enter.
var is_water_cell: Callable
# Routes through water cost this many times as much as the same distance over land.
const WATER_PATH_COST := 2.0
# The same map with water walkable, used by creatures that can traverse water.
var swim_grid: NavigationGrid
# Callable(cell: Vector2i) -> bool: a solid object (such as a Gate) occupies the cell.
var object_blocks_movement: Callable

# Terrain-derived caches; call invalidate_caches() whenever terrain or objects change.
var traverse_cache: Dictionary = {}
var walkable_cache: Dictionary = {}
# Cell centre -> distance to the nearest blocked cell (capped); built lazily.
var clearance_cache: Dictionary = {}
# Creature radius -> {cell: region id}; cells in the same region can reach each other.
var region_cache: Dictionary = {}
var wanted_region_radii: Array[float] = []
var region_build: Dictionary = {}


# Binary min-heap of cells ordered by path cost; stale entries are skipped by the caller.
class CellHeap:
	extends RefCounted

	var cells: Array[Vector2i] = []
	var costs: Array[float] = []

	func is_empty() -> bool:
		return cells.is_empty()

	func push(cell: Vector2i, cost: float) -> void:
		cells.append(cell)
		costs.append(cost)
		var index := cells.size() - 1
		while index > 0:
			var parent := (index - 1) / 2
			if costs[parent] <= costs[index]:
				break
			_swap(index, parent)
			index = parent

	func pop() -> Vector2i:
		var top := cells[0]
		var last := cells.size() - 1
		_swap(0, last)
		cells.remove_at(last)
		costs.remove_at(last)
		var index := 0
		while true:
			var left := index * 2 + 1
			var smallest := index
			if left < cells.size() and costs[left] < costs[smallest]:
				smallest = left
			if left + 1 < cells.size() and costs[left + 1] < costs[smallest]:
				smallest = left + 1
			if smallest == index:
				break
			_swap(index, smallest)
			index = smallest
		return top

	func _swap(a: int, b: int) -> void:
		var cell := cells[a]
		cells[a] = cells[b]
		cells[b] = cell
		var cost := costs[a]
		costs[a] = costs[b]
		costs[b] = cost


func configure_map(origin: Vector2i, width: int, height: int) -> void:
	map_origin = origin
	map_width = width
	map_height = height
	refresh_view_size()
	invalidate_caches()
	if swim_grid != null:
		swim_grid.configure_map(origin, width, height)


# Call whenever the viewport is resized; coordinates are cached for speed.
func refresh_view_size() -> void:
	if view_size_provider.is_valid():
		cached_view_size = view_size_provider.call()
	if swim_grid != null:
		swim_grid.refresh_view_size()


func invalidate_caches() -> void:
	traverse_cache.clear()
	walkable_cache.clear()
	clearance_cache.clear()
	region_cache.clear()
	region_build = {}
	if swim_grid != null:
		swim_grid.invalidate_caches()


# Only cells within the clearance window of a changed cell can be affected.
func invalidate_around(cell: Vector2i) -> void:
	if swim_grid != null:
		swim_grid.invalidate_around(cell)
	traverse_cache.clear()
	region_cache.clear()
	region_build = {}
	for x_offset in range(-CLEARANCE_SCAN_CELLS - 1, CLEARANCE_SCAN_CELLS + 2):
		for y_offset in range(-CLEARANCE_SCAN_CELLS - 1, CLEARANCE_SCAN_CELLS + 2):
			var nearby := cell + Vector2i(x_offset, y_offset)
			walkable_cache.erase(nearby)
			clearance_cache.erase(nearby)


# False only when no route can exist for a creature of this radius, so impossible
# orders are rejected without searching the whole connected area. Regions are built
# in the background per radius (advance_region_builds) and rebuilt after terrain
# changes; until they are ready, every order is allowed and A* decides.
func may_be_reachable(start: Vector2i, goal: Vector2i, physical_radius: float) -> bool:
	if not region_cache.has(physical_radius):
		if not wanted_region_radii.has(physical_radius):
			wanted_region_radii.append(physical_radius)
		return true
	var regions: Dictionary = region_cache[physical_radius]
	# A start or goal outside every region (e.g. a creature standing in a Gate) is left to A*.
	if not regions.has(start) or not regions.has(goal):
		return true
	return regions[start] == regions[goal]


# Builds wanted regions until the time budget is spent (0 = finish them all).
func advance_region_builds(budget_usec: int = 0) -> void:
	var started := Time.get_ticks_usec()
	if swim_grid != null:
		swim_grid.advance_region_builds(budget_usec)
	while not wanted_region_radii.is_empty():
		var radius: float = wanted_region_radii[0]
		if region_cache.has(radius):
			wanted_region_radii.pop_front()
			continue
		if region_build.is_empty() or region_build["radius"] != radius:
			region_build = {
				"radius": radius,
				"regions": {},
				"next_id": 0,
				"scan": 0,
				"stack": [] as Array[Vector2i],
			}
		if not step_region_build(started, budget_usec):
			return
		region_cache[radius] = region_build["regions"]
		region_build = {}
		wanted_region_radii.pop_front()


# Returns true when the build in region_build is complete.
func step_region_build(started: int, budget_usec: int) -> bool:
	var radius: float = region_build["radius"]
	var regions: Dictionary = region_build["regions"]
	var stack: Array[Vector2i] = region_build["stack"]
	var processed := 0
	while true:
		if stack.is_empty():
			var scan: int = region_build["scan"]
			var seed_cell := NO_CELL
			while scan < map_width * map_height:
				var candidate := map_origin + Vector2i(scan % map_width, scan / map_width)
				scan += 1
				if not regions.has(candidate) and is_walkable(candidate):
					seed_cell = candidate
					break
			region_build["scan"] = scan
			if seed_cell == NO_CELL:
				return true
			regions[seed_cell] = region_build["next_id"]
			region_build["next_id"] += 1
			stack.append(seed_cell)
		var current: Vector2i = stack.pop_back()
		for offset in PATH_DIRECTIONS:
			var next_cell: Vector2i = current + offset
			if regions.has(next_cell) or not can_traverse(current, next_cell, radius):
				continue
			regions[next_cell] = regions[current]
			stack.append(next_cell)
		processed += 1
		if budget_usec > 0 and processed % 32 == 0:
			if Time.get_ticks_usec() - started >= budget_usec:
				return false
	return true


func clearance_at(cell: Vector2i) -> float:
	if clearance_cache.has(cell):
		return clearance_cache[cell]
	var center := cell_to_screen(cell)
	var nearest_squared := CLEARANCE_CAP * CLEARANCE_CAP
	for x_offset in range(-CLEARANCE_SCAN_CELLS, CLEARANCE_SCAN_CELLS + 1):
		for y_offset in range(-CLEARANCE_SCAN_CELLS, CLEARANCE_SCAN_CELLS + 1):
			var other := cell + Vector2i(x_offset, y_offset)
			if is_walkable(other):
				continue
			nearest_squared = minf(nearest_squared, squared_distance_to_cell_diamond(center, other))
	var clearance := sqrt(nearest_squared)
	clearance_cache[cell] = clearance
	return clearance


func squared_distance_to_cell_diamond(position: Vector2, cell: Vector2i) -> float:
	var center := cell_to_screen(cell)
	var offset := position - center
	var half_width := TILE_WIDTH * 0.5
	var half_height := TILE_HEIGHT * 0.5
	if absf(offset.x) / half_width + absf(offset.y) / half_height <= 1.0:
		return 0.0
	var top := center + Vector2(0.0, -half_height)
	var right := center + Vector2(half_width, 0.0)
	var bottom := center + Vector2(0.0, half_height)
	var left := center + Vector2(-half_width, 0.0)
	return minf(
		minf(
			distance_squared_to_segment(position, top, right),
			distance_squared_to_segment(position, right, bottom)
		),
		minf(
			distance_squared_to_segment(position, bottom, left),
			distance_squared_to_segment(position, left, top)
		)
	)


func is_water(cell: Vector2i) -> bool:
	return is_water_cell.is_valid() and is_water_cell.call(cell)


# The grid a creature navigates on: swimmers also treat water as walkable.
func grid_for(can_swim: bool) -> NavigationGrid:
	if not can_swim:
		return self
	if swim_grid == null:
		swim_grid = NavigationGrid.new()
		swim_grid.view_size_provider = func() -> Vector2:
			return view_size_provider.call() if view_size_provider.is_valid() else Vector2.ZERO
		swim_grid.terrain_walkable = func(cell: Vector2i) -> bool:
			return terrain_walkable.call(cell) or is_water(cell)
		swim_grid.object_blocks_movement = func(cell: Vector2i) -> bool:
			return object_blocks_movement.call(cell)
		swim_grid.is_water_cell = func(cell: Vector2i) -> bool: return is_water(cell)
		swim_grid.configure_map(map_origin, map_width, map_height)
	return swim_grid


func is_walkable(cell: Vector2i) -> bool:
	if walkable_cache.has(cell):
		return walkable_cache[cell]
	var walkable: bool = (
		not object_blocks_movement.call(cell) and terrain_walkable.call(cell)
	)
	walkable_cache[cell] = walkable
	return walkable

func has_terrain_clearance(
	position: Vector2, radius: float, allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	var center_cell := screen_to_cell(position)
	if allowed_blocked_cell == NO_CELL and radius < FAST_CLEARANCE_MAX_RADIUS:
		var offset_from_centre := position.distance_to(cell_to_screen(center_cell))
		if clearance_at(center_cell) - offset_from_centre >= radius:
			return true
	# Cells two steps away are further than TILE_HEIGHT from anywhere in this cell.
	var reach := 1 if radius < TILE_HEIGHT * 0.75 else 2
	for x_offset in range(-reach, reach + 1):
		for y_offset in range(-reach, reach + 1):
			var cell := center_cell + Vector2i(x_offset, y_offset)
			if allowed_blocked_cell != NO_CELL and cell == allowed_blocked_cell:
				continue
			if is_walkable(cell):
				continue
			if circle_overlaps_cell_diamond(position, radius, cell):
				return false
	return true

func circle_overlaps_cell_diamond(position: Vector2, radius: float, cell: Vector2i) -> bool:
	var center := cell_to_screen(cell)
	var offset := position - center
	var half_width := TILE_WIDTH * 0.5
	var half_height := TILE_HEIGHT * 0.5
	if absf(offset.x) / half_width + absf(offset.y) / half_height <= 1.0:
		return true
	if radius <= 0.0:
		return false
	var top := center + Vector2(0.0, -half_height)
	var right := center + Vector2(half_width, 0.0)
	var bottom := center + Vector2(0.0, half_height)
	var left := center + Vector2(-half_width, 0.0)
	var radius_squared := radius * radius
	return (
		distance_squared_to_segment(position, top, right) < radius_squared
		or distance_squared_to_segment(position, right, bottom) < radius_squared
		or distance_squared_to_segment(position, bottom, left) < radius_squared
		or distance_squared_to_segment(position, left, top) < radius_squared
	)

func distance_squared_to_segment(point: Vector2, start: Vector2, finish: Vector2) -> float:
	var segment := finish - start
	var projection := clampf(
		(point - start).dot(segment) / segment.length_squared(), 0.0, 1.0
	)
	return point.distance_squared_to(start + segment * projection)

func find_path(
	start: Vector2i,
	goal: Vector2i,
	physical_radius: float = 0.0,
	crowd: PathCrowd = null,
	simplify: bool = true
) -> Array[Vector2i]:
	var search := PathSearch.new(self, start, goal, physical_radius, crowd)
	search.run()
	var result := search.cell_route()
	if result.is_empty() or not simplify:
		return result
	return simplify_path(start, result, physical_radius, search.allowed_start_cell, crowd)

func simplify_path(
	start: Vector2i,
	route: Array[Vector2i],
	physical_radius: float = 0.0,
	allowed_start_cell: Vector2i = NO_CELL,
	crowd: PathCrowd = null
) -> Array[Vector2i]:
	var simplified: Array[Vector2i] = []
	var anchor := start
	var index := 0
	while index < route.size():
		var farthest := index
		for candidate in range(mini(route.size() - 1, index + ROUTE_SHORTCUT_WINDOW), index - 1, -1):
			if crowd != null and crowd.blocks_segment(
				crowd.start_position if anchor == start else cell_to_screen(anchor),
				cell_to_screen(route[candidate])
			):
				continue
			if line_is_clear(anchor, route[candidate], physical_radius, allowed_start_cell):
				farthest = candidate
				break
		simplified.append(route[farthest])
		anchor = route[farthest]
		index = farthest + 1
	return simplified

func line_is_clear(
	start: Vector2i,
	finish: Vector2i,
	physical_radius: float = 0.0,
	allowed_start_cell: Vector2i = NO_CELL
) -> bool:
	var line := grid_line(start, finish)
	for index in range(1, line.size()):
		if not can_traverse(line[index - 1], line[index], physical_radius, allowed_start_cell):
			return false
	return true

func can_traverse(
	from_cell: Vector2i,
	to_cell: Vector2i,
	physical_radius: float = 0.0,
	allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	return compute_can_traverse(from_cell, to_cell, physical_radius, allowed_blocked_cell)

func compute_can_traverse(
	from_cell: Vector2i,
	to_cell: Vector2i,
	physical_radius: float,
	allowed_blocked_cell: Vector2i
) -> bool:
	if not inside_map(to_cell) or not is_walkable(to_cell):
		return false
	var dx := to_cell.x - from_cell.x
	var dy := to_cell.y - from_cell.y
	if dx != 0 and dy != 0:
		# Prevent diagonal movement from slipping between two solid rock corners.
		var horizontal_cell := Vector2i(from_cell.x + dx, from_cell.y)
		var vertical_cell := Vector2i(from_cell.x, from_cell.y + dy)
		if not is_walkable(horizontal_cell) or not is_walkable(vertical_cell):
			return false
	if physical_radius <= 0.0:
		return true
	if allowed_blocked_cell == NO_CELL and physical_radius < FAST_CLEARANCE_MAX_RADIUS:
		# Distance to terrain changes by at most the distance moved, so centre
		# clearances decide most edges without sampling along them.
		var from_clearance := clearance_at(from_cell)
		var to_clearance := clearance_at(to_cell)
		if from_clearance < physical_radius or to_clearance < physical_radius:
			return false
		var edge_length := cell_to_screen(from_cell).distance_to(cell_to_screen(to_cell))
		if (from_clearance + to_clearance - edge_length) * 0.5 >= physical_radius:
			return true
	if allowed_blocked_cell != NO_CELL:
		return segment_has_terrain_clearance(
			cell_to_screen(from_cell), cell_to_screen(to_cell), physical_radius, allowed_blocked_cell
		)
	# Sampling is only needed for tight edges; those results depend only on
	# terrain, so they are cached until a tile changes.
	var key := [from_cell, to_cell, snappedf(physical_radius, 0.01)]
	if not traverse_cache.has(key):
		traverse_cache[key] = segment_has_terrain_clearance(
			cell_to_screen(from_cell), cell_to_screen(to_cell), physical_radius, NO_CELL
		)
	return traverse_cache[key]

# Reference implementation without the clearance shortcut, for tests.
func compute_can_traverse_exact(from_cell: Vector2i, to_cell: Vector2i, radius: float) -> bool:
	if not inside_map(to_cell) or not is_walkable(to_cell):
		return false
	var dx := to_cell.x - from_cell.x
	var dy := to_cell.y - from_cell.y
	if dx != 0 and dy != 0:
		if not is_walkable(Vector2i(from_cell.x + dx, from_cell.y)) or not is_walkable(Vector2i(from_cell.x, from_cell.y + dy)):
			return false
	return segment_has_terrain_clearance(cell_to_screen(from_cell), cell_to_screen(to_cell), radius, NO_CELL)

func segment_has_terrain_clearance(
	start: Vector2,
	finish: Vector2,
	radius: float,
	allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	var segment := finish - start
	var sample_count := maxi(1, ceili(segment.length() / MAX_MOVEMENT_STEP))
	for sample in range(sample_count + 1):
		var position := start + segment * (float(sample) / sample_count)
		if not has_terrain_clearance(position, radius, allowed_blocked_cell):
			return false
	return true

func smooth_route_from(
	start_position: Vector2,
	route_cells: Array[Vector2i],
	physical_radius: float,
	target_position: Vector2 = Vector2.INF,
	crowd: PathCrowd = null
) -> Array[Vector2]:
	var waypoints: Array[Vector2] = []
	if route_cells.is_empty():
		return waypoints

	var raw_points := raw_route_points(start_position, route_cells, target_position)
	var pulled := pull_string(raw_points, physical_radius, crowd)
	return round_pulled_route(start_position, route_cells, pulled, physical_radius)


func raw_route_points(
	start_position: Vector2, route_cells: Array[Vector2i], target_position: Vector2
) -> Array[Vector2]:
	var raw_points: Array[Vector2] = [start_position]
	for cell in route_cells:
		raw_points.append(cell_to_screen(cell))
	if target_position.is_finite():
		raw_points[-1] = target_position
	return raw_points


# Second half of smoothing: round the corners of a pulled route and validate it.
func round_pulled_route(
	start_position: Vector2,
	route_cells: Array[Vector2i],
	pulled: Array[Vector2],
	physical_radius: float
) -> Array[Vector2]:
	var waypoints: Array[Vector2] = []
	var raw_points: Array[Vector2] = [start_position]
	# Remove points along a straight run so turns are rounded instead of stopping
	# at every tile center.
	var corners: Array[Vector2] = [start_position]
	raw_points = pulled
	for index in range(1, raw_points.size() - 1):
		var previous := corners[corners.size() - 1]
		var current := raw_points[index]
		var following := raw_points[index + 1]
		var incoming := current - previous
		var outgoing := following - current
		var is_straight := absf(incoming.normalized().cross(outgoing.normalized())) < 0.01 and incoming.dot(outgoing) > 0.0
		if not is_straight:
			corners.append(current)
	corners.append(raw_points[-1])

	# Wide blends make open-ground turns flow; tighter ones are fallbacks where
	# terrain is close.
	for max_radius in CORNER_BLEND_RADII:
		waypoints = round_corners(corners, max_radius)
		if waypoints_are_traversable(start_position, waypoints, physical_radius):
			return waypoints
	waypoints = pulled.slice(1)
	if not waypoints_are_traversable(start_position, waypoints, physical_radius):
		waypoints.clear()
		for cell in route_cells:
			waypoints.append(cell_to_screen(cell))
	if not waypoints_are_traversable(start_position, waypoints, physical_radius):
		waypoints.clear()
	return waypoints

# Walks the cell route but cuts straight across open ground: each leg goes to the
# farthest route point that is still terrain-safe, so paths are not tied to cell
# centres.
func pull_string(
	points: Array[Vector2], physical_radius: float, crowd: PathCrowd
) -> Array[Vector2]:
	var result: Array[Vector2] = [points[0]]
	var anchor_index := 0
	while anchor_index < points.size() - 1:
		anchor_index = pull_string_leg(points, result, anchor_index, physical_radius, crowd)
	return result


# Adds the farthest safe point from the anchor to `result`; returns its index.
func pull_string_leg(
	points: Array[Vector2],
	result: Array[Vector2],
	anchor_index: int,
	physical_radius: float,
	crowd: PathCrowd
) -> int:
	var next_index := anchor_index + 1
	for candidate in range(mini(points.size() - 1, anchor_index + ROUTE_SHORTCUT_WINDOW), anchor_index, -1):
		var from_point := result[-1]
		var to_point := points[candidate]
		if crowd != null and crowd.blocks_segment(from_point, to_point):
			continue
		var leg: Array[Vector2] = [to_point]
		if waypoints_are_traversable(from_point, leg, physical_radius):
			next_index = candidate
			break
	result.append(points[next_index])
	return next_index

func round_corners(corners: Array[Vector2], max_radius: float) -> Array[Vector2]:
	var waypoints: Array[Vector2] = []
	for index in range(1, corners.size() - 1):
		var previous := corners[index - 1]
		var corner := corners[index]
		var following := corners[index + 1]
		var radius := minf(
			max_radius, minf(previous.distance_to(corner), corner.distance_to(following)) * 0.5
		)
		var entry := corner + (previous - corner).normalized() * radius
		var exit_point := corner + (following - corner).normalized() * radius
		var samples := maxi(8, ceili(radius / 3.0))
		waypoints.append(entry)
		for sample in range(1, samples + 1):
			var t := float(sample) / samples
			var inverse_t := 1.0 - t
			waypoints.append(
				entry * inverse_t * inverse_t + corner * 2.0 * inverse_t * t + exit_point * t * t
			)
	waypoints.append(corners[-1])
	return waypoints

func waypoints_are_traversable(
	start_position: Vector2, waypoints: Array[Vector2], physical_radius: float = 0.0
) -> bool:
	var start_cell := screen_to_cell(start_position)
	var allowed_start_cell := (
		start_cell if object_blocks_movement.call(start_cell) else NO_CELL
	)
	var can_leap := allowed_start_cell == NO_CELL and physical_radius < FAST_CLEARANCE_MAX_RADIUS
	var previous_cell := start_cell
	var previous_position := start_position
	var has_left_start_cell := false
	var step := MAX_MOVEMENT_STEP
	for point in waypoints:
		var segment := point - previous_position
		var length := segment.length()
		if length < 0.001:
			continue
		var direction := segment / length
		var travelled := 0.0
		while travelled < length:
			travelled = minf(length, travelled + step)
			var position := previous_position + direction * travelled
			var current_cell := screen_to_cell(position)
			if not has_terrain_clearance(position, physical_radius, allowed_start_cell):
				return false
			# Far from any terrain, the next samples cannot fail, so skip ahead by the
			# spare clearance instead of checking every few pixels.
			step = MAX_MOVEMENT_STEP
			# Only when no blocked cell is within reach, so the diagonal-corner rule
			# cannot apply either.
			if can_leap and clearance_at(current_cell) >= CLEARANCE_CAP:
				var spare := (
					clearance_at(current_cell)
					- position.distance_to(cell_to_screen(current_cell))
					- physical_radius
				)
				if spare > MAX_MOVEMENT_STEP * 2.0:
					step = spare * 0.5
					previous_cell = current_cell
					has_left_start_cell = true
					continue
			if current_cell == previous_cell:
				if not is_walkable(current_cell) and not (
					not has_left_start_cell
					and current_cell == start_cell
					and object_blocks_movement.call(start_cell)
				):
					return false
			elif not can_traverse(previous_cell, current_cell):
				return false
			if current_cell != start_cell:
				has_left_start_cell = true
			previous_cell = current_cell
		previous_position = point
	return true

func cell_to_screen(cell: Vector2i) -> Vector2:
	var view_size := cached_view_size
	var relative := cell - map_origin
	var iso_x := float(relative.x - relative.y) - float(map_width - map_height) * 0.5
	var iso_y := float(relative.x + relative.y) - float(map_width + map_height - 2) * 0.5
	return Vector2(view_size.x * 0.5 + iso_x * TILE_WIDTH * 0.5, 360.0 + iso_y * TILE_HEIGHT * 0.5)

func screen_to_cell(point: Vector2) -> Vector2i:
	var view_size := cached_view_size
	var iso_x := (point.x - view_size.x * 0.5) / (TILE_WIDTH * 0.5) + float(map_width - map_height) * 0.5
	var iso_y := (point.y - 360.0) / (TILE_HEIGHT * 0.5) + float(map_width + map_height - 2) * 0.5
	return map_origin + Vector2i(roundi((iso_x + iso_y) * 0.5), roundi((iso_y - iso_x) * 0.5))

func grid_line(start: Vector2i, finish: Vector2i) -> Array[Vector2i]:
	var points: Array[Vector2i] = []
	var x := start.x
	var y := start.y
	var dx := absi(finish.x - start.x)
	var dy := absi(finish.y - start.y)
	var step_x := 1 if start.x < finish.x else -1
	var step_y := 1 if start.y < finish.y else -1
	var error := dx - dy

	while true:
		points.append(Vector2i(x, y))
		if x == finish.x and y == finish.y:
			break
		var doubled_error := error * 2
		if doubled_error > -dy:
			error -= dy
			x += step_x
		if doubled_error < dx:
			error += dx
			y += step_y
	return points

func inside_map(cell: Vector2i) -> bool:
	return cell.x >= map_origin.x and cell.x < map_origin.x + map_width and cell.y >= map_origin.y and cell.y < map_origin.y + map_height
