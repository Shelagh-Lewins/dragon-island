# Creature-level navigation: route planning for a creature, local steering with
# lookahead, stuck detection, and crowd-aware replanning. Terrain queries go
# through NavigationGrid; the host supplies the creature list.
class_name CreatureNavigator
extends RefCounted

# Emitted when a creature gives up on its route.
signal route_abandoned(token: CreatureToken)
# Emitted when an idle creature should step aside to the given position.
signal make_way_requested(blocker: CreatureToken, position: Vector2)

const CREATURE_SEPARATION_GAP := 2.0
const STEER_ANGLE_DEGREES := 15.0
const STEER_ANGLE_STEPS := 6
const STEER_CREATURE_LOOKAHEAD := 26.0
const STEER_TERRAIN_LOOKAHEAD := 12.0
const STUCK_CHECK_SECONDS := 0.5
const STUCK_MIN_PROGRESS_RATIO := 0.3
const MAX_STUCK_REPLANS := 3
const CREATURE_PATH_PENALTY := 400.0
# Time spent per frame on queued stuck replans.
const REPLAN_BUDGET_USEC := 3000
const BUCKET_SIZE := 64.0
const NO_CELL := NavigationGrid.NO_CELL
const MAX_MOVEMENT_STEP := NavigationGrid.MAX_MOVEMENT_STEP

var grid: NavigationGrid
# Callable() -> Array[CreatureToken]: every creature that currently exists.
var creatures_source: Callable
# Callable(token: CreatureToken) -> bool: the creature may be asked to step aside.
var is_idle: Callable
var pending_replans: Array[CreatureToken] = []
var pending_routes: Array[Dictionary] = []
# Spatial hash of creatures: bucket key -> Array[CreatureToken]. Rebuilt once per
# frame and updated whenever the navigator moves a creature, so queries are exact.
var creature_buckets: Dictionary = {}
var creature_bucket_keys: Dictionary = {}
var largest_creature_radius := 0.0


# Swimmers slow down while standing in water.
func terrain_speed_multiplier(token: CreatureToken) -> float:
	if token.stats.can_traverse_water and grid.is_water(grid.screen_to_cell(token.global_position)):
		return token.stats.water_speed_multiplier
	return 1.0


# The grid a creature navigates on: swimmers may cross water.
func grid_of(token: CreatureToken) -> NavigationGrid:
	return grid.grid_for(token.stats.can_traverse_water)


func _init(navigation_grid: NavigationGrid) -> void:
	grid = navigation_grid


func bucket_key(world_position: Vector2) -> Vector2i:
	return Vector2i((world_position / BUCKET_SIZE).floor())


func rebuild_creature_index() -> void:
	creature_buckets.clear()
	creature_bucket_keys.clear()
	largest_creature_radius = 0.0
	for token: CreatureToken in creatures_source.call():
		add_to_creature_index(token)


func add_to_creature_index(token: CreatureToken) -> void:
	var key := bucket_key(token.global_position)
	if not creature_buckets.has(key):
		creature_buckets[key] = []
	creature_buckets[key].append(token)
	creature_bucket_keys[token] = key
	largest_creature_radius = maxf(largest_creature_radius, token.physical_radius_pixels)


func update_creature_bucket(token: CreatureToken) -> void:
	var key := bucket_key(token.global_position)
	var old_key: Variant = creature_bucket_keys.get(token)
	if old_key == null:
		add_to_creature_index(token)
		return
	if old_key == key:
		return
	creature_buckets[old_key].erase(token)
	if not creature_buckets.has(key):
		creature_buckets[key] = []
	creature_buckets[key].append(token)
	creature_bucket_keys[token] = key


# Creatures that could be within `reach` pixels of a point, plus the largest creature
# radius, so callers can still apply their own exact distance tests.
func creatures_near(world_position: Vector2, reach: float) -> Array[CreatureToken]:
	var result: Array[CreatureToken] = []
	var margin := reach + largest_creature_radius + CREATURE_SEPARATION_GAP
	var low := bucket_key(world_position - Vector2(margin, margin))
	var high := bucket_key(world_position + Vector2(margin, margin))
	for x in range(low.x, high.x + 1):
		for y in range(low.y, high.y + 1):
			var bucket: Variant = creature_buckets.get(Vector2i(x, y))
			if bucket != null:
				for other: CreatureToken in bucket:
					if not other.is_dead:
						result.append(other)
	return result


func advance_along_waypoints(
	token: CreatureToken, waypoints: Array[Vector2], time_step: float, movement_speed: float
) -> void:
	token.is_moving = false
	var remaining_distance := movement_speed * time_step * terrain_speed_multiplier(token)
	while remaining_distance > 0.0 and not waypoints.is_empty():
		var offset := waypoints[0] - token.global_position
		var distance := offset.length()
		var is_final := waypoints.size() == 1
		if distance < 0.01 or (not is_final and distance <= MAX_MOVEMENT_STEP * 0.5):
			waypoints.pop_front()
			continue
		var step_distance := minf(remaining_distance, minf(distance, MAX_MOVEMENT_STEP))
		var direction := steer_direction(token, offset / distance, step_distance)
		if direction.is_zero_approx():
			if is_final and distance <= STEER_CREATURE_LOOKAHEAD:
				waypoints.clear()
			break
		token.movement_direction = direction
		token.global_position += direction * step_distance
		update_creature_bucket(token)
		token.is_moving = true
		remaining_distance -= step_distance
		release_gate_exit(token)
	if waypoints.is_empty():
		token.replan_count = 0
	update_stuck_state(token, movement_speed, time_step)

func release_gate_exit(token: CreatureToken) -> void:
	if (
		token.gate_exit_start_cell != NO_CELL
		and grid_of(token).has_terrain_clearance(token.global_position, token.physical_radius_pixels)
	):
		token.gate_exit_start_cell = NO_CELL

# Picks the direction closest to the desired heading that can be taken now and
# keeps a short corridor ahead clear of terrain and other creatures.
func steer_direction(
	token: CreatureToken, desired_direction: Vector2, step_distance: float
) -> Vector2:
	var combat_target: CreatureToken
	if not token.manual_order_active and not token.is_exiting_gate and token.combat_target_id != 0:
		combat_target = instance_from_id(token.combat_target_id) as CreatureToken
	var blocker := creature_blocking_corridor(token, desired_direction, combat_target)
	var turn_sign := steer_turn_sign(token, desired_direction, blocker)
	for index in range(STEER_ANGLE_STEPS * 2 + 1):
		var direction := desired_direction
		var side := turn_sign * (1 if index % 2 == 1 else -1)
		if index > 0:
			var angle := deg_to_rad(STEER_ANGLE_DEGREES * ceili(index / 2.0))
			direction = desired_direction.rotated(angle * side)
		if not can_step(token, direction, step_distance):
			continue
		if index > 0 and not grid_of(token).segment_has_terrain_clearance(
			token.global_position,
			token.global_position + direction * STEER_TERRAIN_LOOKAHEAD,
			token.physical_radius_pixels,
			token.gate_exit_start_cell
		):
			continue
		if creature_blocking_corridor(token, direction, combat_target) != null:
			continue
		if index > 0:
			token.steer_sign = side
		return direction
	return Vector2.ZERO

func steer_turn_sign(
	token: CreatureToken, desired_direction: Vector2, blocker: CreatureToken
) -> int:
	if blocker == null:
		return token.steer_sign if token.steer_sign != 0 else 1
	var cross := desired_direction.cross(blocker.global_position - token.global_position)
	if absf(cross) > CREATURE_SEPARATION_GAP:
		return -1 if cross > 0.0 else 1
	return token.steer_sign if token.steer_sign != 0 else 1

func creature_blocking_corridor(
	token: CreatureToken, direction: Vector2, ignored: CreatureToken
) -> CreatureToken:
	var start := token.global_position
	var finish := start + direction * STEER_CREATURE_LOOKAHEAD
	var nearest: CreatureToken
	var nearest_distance := INF
	for other: CreatureToken in creatures_near(token.global_position, STEER_CREATURE_LOOKAHEAD):
		if other == token or other == ignored or not other.visible:
			continue
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		var to_other := other.global_position - start
		var distance := to_other.length()
		if distance < minimum_distance:
			if direction.dot(to_other) <= 0.0:
				continue
		elif grid.distance_squared_to_segment(other.global_position, start, finish) >= (
			minimum_distance * minimum_distance
		):
			continue
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = other
	return nearest

func can_step(token: CreatureToken, direction: Vector2, step_distance: float) -> bool:
	var candidate_position := token.global_position + direction * step_distance
	if not can_traverse_position(token, candidate_position):
		return false
	for other: CreatureToken in creatures_near(
		token.global_position, step_distance + token.physical_radius_pixels
	):
		if other == token or not other.visible:
			continue
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		var candidate_distance := candidate_position.distance_to(other.global_position)
		if (
			candidate_distance < minimum_distance
			and candidate_distance < token.global_position.distance_to(other.global_position)
		):
			return false
	return true

func update_stuck_state(token: CreatureToken, movement_speed: float, time_step: float) -> void:
	if token.waypoints.is_empty():
		token.stuck_seconds = 0.0
		return
	if token.stuck_seconds == 0.0:
		token.stuck_anchor = token.global_position
	token.stuck_seconds += time_step
	if token.stuck_seconds < STUCK_CHECK_SECONDS:
		return
	var expected_progress := movement_speed * STUCK_CHECK_SECONDS * STUCK_MIN_PROGRESS_RATIO
	var made_progress := token.global_position.distance_to(token.stuck_anchor) >= expected_progress
	token.stuck_seconds = 0.0
	if made_progress:
		return
	if ask_idle_creature_to_make_way(token):
		return
	token.replan_count += 1
	if token.replan_count > MAX_STUCK_REPLANS:
		abandon_route(token)
	elif not pending_replans.has(token):
		# The creature keeps steering along its current route until the replan runs.
		pending_replans.append(token)


func abandon_route(token: CreatureToken) -> void:
	token.waypoints.clear()
	token.replan_count = 0
	route_abandoned.emit(token)


# Runs queued replans until the time budget is spent; at least one always runs, so
# the queue cannot starve. Call once per frame.
func process_replans(budget_usec: int = REPLAN_BUDGET_USEC) -> void:
	var started := Time.get_ticks_usec()
	grid.advance_region_builds(budget_usec)
	while not pending_routes.is_empty():
		var job: Dictionary = pending_routes[0]
		var token: CreatureToken = job["token"]
		if not is_instance_valid(token) or token.is_dead:
			pending_routes.pop_front()
			continue
		var search: PathSearch = job["search"]
		var remaining := budget_usec - (Time.get_ticks_usec() - started)
		if remaining <= 0:
			return
		if not job.has("finisher"):
			if not search.run(remaining):
				return
			job["finisher"] = RouteFinisher.new(
				grid_of(token), search, token.global_position, job["target"], token.physical_radius_pixels
			)
			remaining = budget_usec - (Time.get_ticks_usec() - started)
			if remaining <= 0:
				return
		var finisher: RouteFinisher = job["finisher"]
		if not finisher.run(remaining):
			return
		pending_routes.pop_front()
		(job["on_done"] as Callable).call(finisher.waypoints)
	while not pending_replans.is_empty():
		if Time.get_ticks_usec() - started >= budget_usec:
			return
		var token: CreatureToken = pending_replans.pop_front()
		if is_instance_valid(token) and not token.is_dead and not token.waypoints.is_empty():
			if not replan_around_creatures(token):
				abandon_route(token)


# A creature standing still in the way steps aside, like a person in a corridor.
func ask_idle_creature_to_make_way(token: CreatureToken) -> bool:
	var goal: Vector2 = token.waypoints[-1]
	var heading := (token.waypoints[0] - token.global_position).normalized()
	var blocker: CreatureToken
	var blocker_distance := INF
	for other: CreatureToken in creatures_near(
		token.global_position, STEER_CREATURE_LOOKAHEAD + token.physical_radius_pixels
	):
		if other == token or not other.visible or not is_idle.call(other):
			continue
		var to_other := other.global_position - token.global_position
		var reach := token.physical_radius_pixels + other.physical_radius_pixels + STEER_CREATURE_LOOKAHEAD
		if to_other.length() < reach and heading.dot(to_other) > 0.0 and to_other.length() < blocker_distance:
			blocker = other
			blocker_distance = to_other.length()
	if blocker == null:
		return false
	var lane_end := token.global_position + heading * (token.global_position.distance_to(goal) + 1.0)
	var clearance := token.physical_radius_pixels + blocker.physical_radius_pixels + CREATURE_SEPARATION_GAP + 1.0
	var best := Vector2.INF
	var best_distance := 0.0
	for ring in [10.0, 16.0, 24.0, 32.0]:
		for step in range(16):
			var candidate: Vector2 = blocker.global_position + Vector2.RIGHT.rotated(TAU * step / 16.0) * ring
			if grid.distance_squared_to_segment(candidate, token.global_position, lane_end) < clearance * clearance:
				continue
			if not can_traverse_position(blocker, candidate) or not has_room_for_creature(blocker, candidate):
				continue
			if not grid_of(blocker).segment_has_terrain_clearance(
				blocker.global_position, candidate, blocker.physical_radius_pixels
			):
				continue
			if (candidate - blocker.global_position).dot(token.global_position - blocker.global_position) > 0.0:
				continue
			var from_mover := candidate.distance_to(token.global_position)
			if from_mover > best_distance or not best.is_finite():
				best = candidate
				best_distance = from_mover
		if best.is_finite():
			break
	if not best.is_finite():
		# No room beside the lane: move on ahead of the mover instead.
		for ring in [16.0, 24.0, 32.0, 44.0]:
			var candidate: Vector2 = blocker.global_position + heading * ring
			if (
				can_traverse_position(blocker, candidate)
				and has_room_for_creature(blocker, candidate)
				and grid_of(blocker).segment_has_terrain_clearance(
					blocker.global_position, candidate, blocker.physical_radius_pixels
				)
			):
				best = candidate
	if not best.is_finite():
		return false
	make_way_requested.emit(blocker, best)
	return true

# Routes that squeeze past another creature are penalised rather than forbidden,
# so a blocked creature prefers the long way round but can still go through when
# nothing else exists.
func replan_around_creatures(token: CreatureToken) -> bool:
	var target_position: Vector2 = token.waypoints[-1]
	var crowd := PathCrowd.new()
	crowd.start_position = token.global_position
	crowd.penalty = CREATURE_PATH_PENALTY
	for other: CreatureToken in creatures_source.call():
		if other == token or not other.visible:
			continue
		crowd.positions.append(other.global_position)
		crowd.clearances.append(
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP * 2.0
		)
	var replacement := plan_route(
		token, grid.screen_to_cell(target_position), target_position, crowd
	)
	if replacement.is_empty():
		return false
	token.waypoints.clear()
	token.waypoints.append_array(replacement)
	return true

func plan_route(
	token: CreatureToken,
	destination_cell: Vector2i,
	target_position: Vector2,
	crowd: PathCrowd = null
) -> Array[Vector2]:
	var empty_route: Array[Vector2] = []
	var start_cell := grid_of(token).screen_to_cell(token.global_position)
	if start_cell == destination_cell:
		var direct_route: Array[Vector2] = [target_position]
		return direct_route
	if not grid_of(token).may_be_reachable(start_cell, destination_cell, token.physical_radius_pixels):
		return empty_route
	var search := PathSearch.new(
		grid_of(token), start_cell, destination_cell, token.physical_radius_pixels, crowd
	)
	search.run()
	return finish_route(token, search, target_position)


# Turns a finished search into smoothed waypoints.
func finish_route(
	token: CreatureToken, search: PathSearch, target_position: Vector2
) -> Array[Vector2]:
	var finisher := RouteFinisher.new(
		grid_of(token), search, token.global_position, target_position, token.physical_radius_pixels
	)
	finisher.run(0)
	return finisher.waypoints


# Queues a route request; on_done(route: Array[Vector2]) is called when it is
# ready (empty if unreachable). A newer request from the same creature replaces
# an older one.
func request_route(
	token: CreatureToken, destination_cell: Vector2i, target_position: Vector2, on_done: Callable
) -> void:
	cancel_route_request(token)
	var start_cell := grid_of(token).screen_to_cell(token.global_position)
	if start_cell == destination_cell:
		var direct_route: Array[Vector2] = [target_position]
		on_done.call(direct_route)
		return
	if not grid_of(token).may_be_reachable(start_cell, destination_cell, token.physical_radius_pixels):
		var no_route: Array[Vector2] = []
		on_done.call(no_route)
		return
	pending_routes.append(
		{
			"token": token,
			"search": PathSearch.new(grid_of(token), start_cell, destination_cell, token.physical_radius_pixels),
			"target": target_position,
			"on_done": on_done,
		}
	)


func cancel_route_request(token: CreatureToken) -> void:
	for index in range(pending_routes.size() - 1, -1, -1):
		if pending_routes[index]["token"] == token:
			pending_routes.remove_at(index)


func has_route_request(token: CreatureToken) -> bool:
	for job: Dictionary in pending_routes:
		if job["token"] == token:
			return true
	return false


func can_traverse_position(token: CreatureToken, candidate_position: Vector2) -> bool:
	var current_cell := grid_of(token).screen_to_cell(token.global_position)
	var candidate_cell := grid_of(token).screen_to_cell(candidate_position)
	if current_cell == candidate_cell:
		if not grid_of(token).is_walkable(candidate_cell) and not (
			grid_of(token).object_blocks_movement.call(current_cell) and token.cell == current_cell
		):
			return false
	elif not grid_of(token).can_traverse(current_cell, candidate_cell):
		return false
	return grid_of(token).has_terrain_clearance(
		candidate_position, token.physical_radius_pixels, token.gate_exit_start_cell
	)

func has_room_for_creature(token: CreatureToken, candidate: Vector2) -> bool:
	for other: CreatureToken in creatures_near(candidate, token.physical_radius_pixels):
		if other == token or not other.visible:
			continue
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		if candidate.distance_to(other.global_position) < minimum_distance:
			return false
	return true
