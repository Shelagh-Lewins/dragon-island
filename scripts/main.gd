extends Node2D

const TILE_WIDTH := NavigationGrid.TILE_WIDTH
const TILE_HEIGHT := NavigationGrid.TILE_HEIGHT
const TILE_WIDTH_METERS := 2.0
const PIXELS_PER_METER := TILE_WIDTH / TILE_WIDTH_METERS
const MIN_ZOOM := 0.75
const MAX_ZOOM := 3.0
const DEFAULT_ZOOM := 2.0
const ZOOM_FACTOR := 1.2
const PAN_DRAG_THRESHOLD := 6.0
const TRACKING_DEADZONE_WIDTH_RATIO := 0.6
const TRACKING_DEADZONE_HEIGHT_RATIO := 0.5
const TRACKING_TOP_UI_MARGIN := 132.0
const TRACKING_BOTTOM_UI_MARGIN := 48.0
const MIN_TRACKING_PAN_SPEED := 900.0
const MIN_CREATURE_CLICK_RADIUS := 14.0
const CREATURE_CLICK_PADDING := 12.0
const CREATURE_CELL_OFFSETS: Array[Vector2] = [
	Vector2.ZERO,
	Vector2(14.0, 0.0), Vector2(-14.0, 0.0),
	Vector2(0.0, 8.0), Vector2(0.0, -8.0),
	Vector2(7.0, 7.0), Vector2(-7.0, 7.0),
	Vector2(7.0, -7.0), Vector2(-7.0, -7.0),
	Vector2(21.0, 0.0), Vector2(-21.0, 0.0),
	Vector2(0.0, 12.0), Vector2(0.0, -12.0),
	Vector2(14.0, 7.0), Vector2(-14.0, 7.0),
	Vector2(14.0, -7.0), Vector2(-14.0, -7.0),
]
const MOLE_ARRIVAL_SECONDS := 5.0
const GOBLIN_ARRIVAL_SECONDS := 10.0
const HALFLING_ARRIVAL_SECONDS := 20.0
const SPAWN_RETRY_SECONDS := 0.5
const FOOD_EAT_REACH := 16.0
const FOOD_ARRIVAL_REACH := 40.0
const FOOD_RETRY_SECONDS := 5.0
const LAIR_REACH := 12.0
const LAIR_RETRY_SECONDS := 8.0
const LAIR_MIN_SPACING_CELLS := 2
const LAIR_WALL_WEIGHT := 50.0
const FOOD_SPREAD_ATTEMPTS := 8
const VISION_RADIUS := 4
const NO_CELL := NavigationGrid.NO_CELL
const DIG_APPROACH_DIRECTIONS := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
const DIG_FACE_OFFSET := 12.0
const ELEMENT_CATALOG: LevelElementCatalog = preload("res://resources/level_element_catalog.tres")
const COMBAT_EFFECT_SCENE: PackedScene = preload("res://scenes/creatures/combat_effect.tscn")
var grid := NavigationGrid.new()
var navigator := CreatureNavigator.new(grid)
var brain := CreatureBrain.new()
var cells: Dictionary = {}
var resource_cells: Dictionary = {}
var gate_objects: Dictionary = {}
var terrain_definitions: Dictionary = {}
var creature_definitions: Dictionary = {}
var mole_definition: CreatureDefinition
var goblin_definition: CreatureDefinition
var halfling_definition: CreatureDefinition
var creature_tokens: Array[CreatureToken] = []
var food_objects: Array[FoodObject] = []
var lair_objects: Array[LairObject] = []
# FoodDefinition id -> accumulated expected spontaneous appearances not yet rolled for.
var spontaneous_food_expected: Dictionary = {}
var spontaneous_food_enabled := true
var spontaneous_food_elapsed := 0.0
const SPONTANEOUS_FOOD_INTERVAL := 1.0
var visible_cells: Dictionary = {}
# Vision sources seeing each visible cell: cell -> Array[Vector3] of (x, y, radius) in
# cell units. Tile corners fade with their true distance from these, so the fade is circular.
var vision_sources: Dictionary = {}
const VISION_FADE_TILES := 2.5
# Tile corners in cell units, in the order top, right, bottom, left.
const DIAMOND_CORNERS: Array[Vector2] = [
	Vector2(-0.5, -0.5), Vector2(0.5, -0.5), Vector2(0.5, 0.5), Vector2(-0.5, 0.5)
]
# Set when a creature changes cell; vision is recomputed once per frame.
var vision_dirty := false
var explored_cells: Dictionary = {}
var remembered_cells: Dictionary = {}
var dig_orders: Array[Vector2i] = []
var mole_present := false
var mole_spawned := false
var mole_arrival_remaining := MOLE_ARRIVAL_SECONDS
var goblin_arrival_remaining := GOBLIN_ARRIVAL_SECONDS
var halfling_arrival_remaining := HALFLING_ARRIVAL_SECONDS
var goblin_spawned := false
var halfling_spawned := false
var halfling_timer_started := false
var active_dig_cell := NO_CELL
var dig_progress := 0.0
var dig_assignment_pending := false
var dig_candidate_retry := false
var dig_assignment_failed := false
var pending_dig_candidates: Array[Dictionary] = []
var best_dig_cell := NO_CELL
var best_dig_route: Array[Vector2] = []
var best_dig_distance := INF
var move_into_dug_cell := false
var manual_move_active := false
var manual_route_pending := false
var selected_creature: CreatureToken
# A lair or food item whose details are shown; it cannot be given orders.
var inspected_object: Node2D
var tracked_creature: CreatureToken
var paused := false
var speed_index := 0
var zoom_level := DEFAULT_ZOOM
var view_offset := Vector2.ZERO
var is_middle_panning := false
var left_press_pending := false
var left_press_was_dragged := false
var left_press_can_pan := false
var left_press_start_position := Vector2.ZERO
var speed_options: Array[float] = [1.0, 2.0, 3.0]
var glow_crystals := 0
var status_text := "Click the Magic Mole to select it before giving an order."
var game_outcome := ""
@onready var level_tiles: TileMapLayer = $Level/Terrain/LevelTiles
@onready var object_layer: TileMapLayer = $Level/Objects
@onready var mole_token: CreatureToken = $Level/Creatures/MagicMoleToken
@export var level_display_name := "Underhill"


func _ready() -> void:
	grid.view_size_provider = func() -> Vector2: return get_viewport_rect().size
	grid.terrain_walkable = func(cell: Vector2i) -> bool:
		return _is_walkable_type(str(cells.get(cell, "rock")))
	grid.object_blocks_movement = _object_blocks_movement
	grid.is_water_cell = func(cell: Vector2i) -> bool: return cells.get(cell, "") == "water"
	navigator.creatures_source = _all_live_creatures
	brain.grid = grid
	brain.navigator = navigator
	brain.detect_enemies = _detect_enemies
	brain.find_food = _find_food_for
	navigator.is_idle = _is_idle
	navigator.route_abandoned.connect(_on_route_abandoned)
	navigator.make_way_requested.connect(_on_make_way_requested)
	_update_canvas_transform()
	get_viewport().size_changed.connect(_update_canvas_transform)
	level_tiles.hide()
	for definition in ELEMENT_CATALOG.terrains:
		terrain_definitions[definition.id] = definition
	for definition in ELEMENT_CATALOG.creatures:
		creature_definitions[definition.id] = definition
	mole_definition = creature_definitions.get(&"magic_mole") as CreatureDefinition
	goblin_definition = creature_definitions.get(&"goblin") as CreatureDefinition
	halfling_definition = creature_definitions.get(&"halfling") as CreatureDefinition
	var used_rect := level_tiles.get_used_rect()
	grid.configure_map(used_rect.position, used_rect.size.x, used_rect.size.y)
	for y in range(grid.map_height):
		for x in range(grid.map_width):
			cells[grid.map_origin + Vector2i(x, y)] = "void"
	for cell in level_tiles.get_used_cells():
		var tile_data := level_tiles.get_cell_tile_data(cell)
		if tile_data != null:
			cells[cell] = str(tile_data.get_custom_data("tile_type"))
	# Scene collection instances are added to the Object TileMapLayer at frame end.
	await get_tree().process_frame
	var mole_start_cell := Vector2i(3, 5)
	var found_denizen_gate := false
	for child in object_layer.get_children():
		if not child is GateObject:
			continue
		var gate := child as GateObject
		var gate_cell := object_layer.local_to_map(object_layer.to_local(gate.global_position))
		gate_objects[gate_cell] = gate
		grid.invalidate_caches()
		gate.set_runtime_position(grid.cell_to_screen(gate_cell))
		if not found_denizen_gate and gate.definition != null and gate.definition.faction == &"denizen":
			mole_start_cell = gate_cell
			found_denizen_gate = true
	_register_scene_food()
	mole_token.initialize(mole_definition, mole_start_cell, PIXELS_PER_METER)
	resource_cells[grid.map_origin + Vector2i(6, 5)] = "Glow crystal"
	mole_token.global_position = grid.cell_to_screen(mole_start_cell)
	_sync_creature_layer()
	status_text = "A Magic Mole will arrive from the Denizen Gate in about five seconds."
	_update_vision()
	queue_redraw()


func _process(delta: float) -> void:
	if not paused:
		_advance_death_animations(delta * speed_options[speed_index])
	if paused or not game_outcome.is_empty():
		for token in _all_live_creatures():
			token.is_moving = false
		_update_camera_tracking(delta)
		return
	_process_arrival_timers(delta)
	if not mole_spawned:
		mole_arrival_remaining -= delta * speed_options[speed_index]
		if mole_arrival_remaining <= 0.0:
			_try_spawn_mole_from_gate()
		_update_camera_tracking(delta)
		_sync_creature_layer()
		queue_redraw()
		return

	navigator.rebuild_creature_index()
	# Needs follow simulation time for every living creature, visible or not.
	for token in _all_live_creatures():
		token.advance_needs(delta * speed_options[speed_index], _exertion_of(token))
	_check_needs_deaths()
	_process_food(delta * speed_options[speed_index])
	_process_lairs(delta * speed_options[speed_index])
	_process_mole(delta)
	_process_combat_creatures(delta)
	navigator.process_replans()
	if vision_dirty:
		vision_dirty = false
		_update_vision()

	_update_camera_tracking(delta)
	_sync_creature_layer()
	queue_redraw()


func _process_mole(delta: float) -> void:
	if not mole_present or mole_token.is_dead:
		mole_token.is_moving = false
		mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)
		return
	var time_step := delta * speed_options[speed_index]
	var is_fleeing := _process_mole_fleeing(time_step)
	var movement_speed := mole_token.stats.walk_speed
	if is_fleeing:
		movement_speed = mole_token.stats.run_speed
		mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)
	navigator.advance_along_waypoints(
		mole_token,
		mole_token.waypoints,
		time_step,
		movement_speed
	)

	var cell_under_mole := grid.screen_to_cell(mole_token.global_position)
	if grid.inside_map(cell_under_mole) and navigator.grid_of(mole_token).is_walkable(cell_under_mole) and cell_under_mole != mole_token.cell:
		mole_token.cell = cell_under_mole
		vision_dirty = true
	if is_fleeing:
		return

	var digging_at_face := active_dig_cell != NO_CELL and mole_token.waypoints.is_empty()
	var direction_to_rock := (
		grid.cell_to_screen(active_dig_cell) - mole_token.global_position
		if active_dig_cell != NO_CELL
		else Vector2.DOWN
	)
	mole_token.set_dig_animation(
		digging_at_face, direction_to_rock, delta * speed_options[speed_index]
	)
	if _process_mole_idle_wander(time_step):
		return
	if mole_token.waypoints.is_empty():
		if not mole_token.is_exiting_gate:
			mole_token.gate_exit_start_cell = NO_CELL
		if mole_token.is_exiting_gate:
			mole_token.is_exiting_gate = false
			mole_token.gate_exit_start_cell = NO_CELL
			status_text = "The Magic Mole has moved clear of the Denizen Gate. Click it to select it."
		elif active_dig_cell != NO_CELL and not _can_perform(mole_token, CreatureAction.DIG):
			status_text = "The Magic Mole cannot dig while in water."
			_cancel_active_dig()
		elif active_dig_cell != NO_CELL:
			dig_progress += delta * speed_options[speed_index]
			if dig_progress >= mole_definition.dig_seconds:
				_complete_dig()
		elif move_into_dug_cell:
			move_into_dug_cell = false
			_assign_next_dig()
		elif manual_move_active and not manual_route_pending:
			manual_move_active = false
			status_text = "The Magic Mole reached the selected position."
			if not dig_orders.is_empty():
				_assign_next_dig()
		elif not dig_orders.is_empty():
			_assign_next_dig()
	if dig_candidate_retry and dig_assignment_pending:
		dig_candidate_retry = false
		_request_next_dig_candidate()


func _process_mole_fleeing(time_step: float) -> bool:
	var health_fraction := mole_token.current_health / mole_token.stats.max_health
	if (
		health_fraction < mole_token.stats.self_preservation
		and not _detect_enemies(mole_token).is_empty()
	):
		var decision: CreatureBrain.Decision = brain.decide(mole_token, time_step)
		if decision.action == CreatureBrain.Action.FLEE:
			if (
				mole_token.behaviour_action != CreatureBrain.Action.FLEE
				or manual_move_active
				or manual_route_pending
				or dig_assignment_pending
				or active_dig_cell != NO_CELL
				or move_into_dug_cell
			):
				_interrupt_mole_work_for_flee()
			_begin_behaviour(mole_token, decision.action)
			if decision.destination != NO_CELL:
				_start_route_to_cell(mole_token, decision.destination, mole_token.stats.run_speed)
			mole_token.movement_speed = mole_token.stats.run_speed
			return true
	if mole_token.behaviour_action == CreatureBrain.Action.FLEE:
		if not mole_token.waypoints.is_empty() or navigator.has_route_request(mole_token):
			mole_token.movement_speed = mole_token.stats.run_speed
			return true
		_begin_behaviour(mole_token, CreatureBrain.Action.IDLE)
		brain.reset_idle_behavior(mole_token)
	mole_token.movement_speed = mole_token.stats.walk_speed
	return false


func _process_mole_idle_wander(time_step: float) -> bool:
	mole_token.lair_retry_remaining = maxf(0.0, mole_token.lair_retry_remaining - time_step)
	if not mole_token.is_exiting_gate and _wants_rest(mole_token):
		# Needing rest outranks player orders; a queued dig list resumes after waking.
		if (
			manual_move_active
			or manual_route_pending
			or dig_assignment_pending
			or active_dig_cell != NO_CELL
			or move_into_dug_cell
		):
			_drop_mole_orders_for_rest()
		brain.reset_idle_behavior(mole_token)
		_begin_behaviour(mole_token, CreatureBrain.Action.REST)
		_rest_in_lair(mole_token)
		return true
	if (
		manual_move_active
		or manual_route_pending
		or dig_assignment_pending
		or active_dig_cell != NO_CELL
		or move_into_dug_cell
		or not dig_orders.is_empty()
		or mole_token.is_exiting_gate
	):
		_stop_mole_idle_wander()
		return false
	_end_rest(mole_token)
	var feeding := CreatureBrain.Decision.new()
	if brain.decide_food(mole_token, feeding, time_step):
		brain.reset_idle_behavior(mole_token)
		_begin_behaviour(mole_token, CreatureBrain.Action.EAT)
		_seek_food(mole_token, feeding.food)
		return true
	_stop_mole_feeding()
	if mole_token.stats.idle_behaviour != "wander":
		_stop_mole_idle_wander()
		return false
	var health_fraction := mole_token.current_health / mole_token.stats.max_health
	if (
		health_fraction < mole_token.stats.self_preservation
		and not _detect_enemies(mole_token).is_empty()
	):
		_stop_mole_idle_wander()
		return false
	var decision := CreatureBrain.Decision.new()
	brain.decide_idle(mole_token, decision, time_step)
	if decision.stop_movement:
		navigator.cancel_route_request(mole_token)
		mole_token.waypoints.clear()
	if decision.destination != NO_CELL:
		_start_route_to_cell(mole_token, decision.destination, mole_token.stats.walk_speed)
	return true


func _stop_mole_feeding() -> void:
	if mole_token.behaviour_action == CreatureBrain.Action.EAT:
		navigator.cancel_route_request(mole_token)
		mole_token.waypoints.clear()
		mole_token.food_target_id = 0
		_begin_behaviour(mole_token, CreatureBrain.Action.IDLE)


func _stop_mole_idle_wander() -> void:
	_end_rest(mole_token)
	_stop_mole_feeding()
	if mole_token.idle_wandering:
		navigator.cancel_route_request(mole_token)
		mole_token.waypoints.clear()
	brain.reset_idle_behavior(mole_token)


func _wants_rest(token: CreatureToken) -> bool:
	return _detect_enemies(token).is_empty() and brain.decide_rest(token, CreatureBrain.Decision.new())


func _drop_mole_orders_for_rest() -> void:
	_clear_mole_work()
	status_text = "The Magic Mole is too worn out to continue and goes to rest."


func _interrupt_mole_work_for_flee() -> void:
	_clear_mole_work()
	status_text = "The injured Magic Mole is fleeing from danger."


func _clear_mole_work() -> void:
	navigator.cancel_route_request(mole_token)
	brain.reset_idle_behavior(mole_token)
	manual_move_active = false
	manual_route_pending = false
	_cancel_dig_assignment()
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	dig_assignment_failed = false
	move_into_dug_cell = false
	mole_token.waypoints.clear()
	mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)


func _draw() -> void:
	var view_size := get_viewport_rect().size
	var inverse_zoom := 1.0 / zoom_level
	var canvas_origin := get_viewport().canvas_transform.origin
	draw_set_transform(-canvas_origin * inverse_zoom, 0.0, Vector2.ONE * inverse_zoom)
	draw_rect(Rect2(Vector2.ZERO, view_size), Color("172027"))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
	_draw_map()
	_draw_interface(view_size)


func _draw_map() -> void:
	# Back-to-front order keeps the isometric diamonds from covering the wrong edge.
	for diagonal in range(grid.map_width + grid.map_height - 1):
		for x in range(grid.map_width):
			var y := diagonal - x
			if y < 0 or y >= grid.map_height:
				continue
			var cell := grid.map_origin + Vector2i(x, y)
			_draw_cell(cell)


func _draw_cell(cell: Vector2i) -> void:
	if cells.get(cell, "void") == "void":
		return
	if not explored_cells.has(cell):
		return

	var center := grid.cell_to_screen(cell)
	var half_width := TILE_WIDTH * 0.5
	var half_height := TILE_HEIGHT * 0.5
	var top := center + Vector2(0.0, -half_height)
	var right := center + Vector2(half_width, 0.0)
	var bottom := center + Vector2(0.0, half_height)
	var left := center + Vector2(-half_width, 0.0)
	var diamond := PackedVector2Array([top, right, bottom, left])
	var is_visible: bool = visible_cells.has(cell)
	var tile_type: String = cells.get(cell, "rock") if is_visible else remembered_cells.get(cell, "rock")
	var is_open := _is_walkable_type(tile_type)
	var corner_strength: Array[float] = [0.0, 0.0, 0.0, 0.0]
	if is_visible:
		corner_strength = _corner_strengths(cell)
	var fill_color: Color

	if tile_type == "adamant":
		fill_color = Color("3d4763")
	elif tile_type == "water":
		fill_color = Color("2f6797") if (cell.x + cell.y) % 2 == 0 else Color("35709f")
	elif is_open:
		fill_color = Color("55483b") if (cell.x + cell.y) % 2 == 0 else Color("5e4e3e")
	else:
		fill_color = Color("788276") if (cell.x * 3 + cell.y) % 3 == 0 else Color("68766c")
		# Give the rock a shallow front face so the map reads as a carved volume.
		var left_face := Color("414b46")
		var right_face := Color("343e3b")
		left_face = left_face.darkened(0.62 * (1.0 - (corner_strength[3] + corner_strength[2]) * 0.5))
		right_face = right_face.darkened(0.62 * (1.0 - (corner_strength[1] + corner_strength[2]) * 0.5))
		draw_colored_polygon(
			PackedVector2Array([left, bottom, bottom + Vector2(0, 7), left + Vector2(0, 7)]),
			left_face
		)
		draw_colored_polygon(
			PackedVector2Array([right, bottom, bottom + Vector2(0, 7), right + Vector2(0, 7)]),
			right_face
		)

	var corner_colors := PackedColorArray()
	for strength: float in corner_strength:
		corner_colors.append(fill_color.darkened(0.62 * (1.0 - strength)))
	draw_polygon(diamond, corner_colors)
	var edge_color := Color("202b2a") if is_visible else Color("11191c")
	draw_polyline(PackedVector2Array([top, right, bottom, left, top]), edge_color, 1.5, true)
	if tile_type == "adamant":
		draw_line(center + Vector2(-12, 2), center + Vector2(-2, -7), Color("a8c5dd"), 2.0)
		draw_line(center + Vector2(-2, -7), center + Vector2(9, 1), Color("829bb5"), 2.0)

	if dig_orders.has(cell):
		var outline_color := Color("ffd166") if cell == active_dig_cell else Color("e99b55")
		draw_polyline(PackedVector2Array([top, right, bottom, left, top]), outline_color, 3.0, true)
		if cell == active_dig_cell and dig_progress > 0.0:
			var percent := clampf(dig_progress / mole_definition.dig_seconds, 0.0, 1.0)
			draw_rect(Rect2(center + Vector2(-22, 13), Vector2(44 * percent, 4)), Color("ffd166"))


# Brightness (0 = remembered, 1 = fully lit) at each corner of a visible tile.
func _corner_strengths(cell: Vector2i) -> Array[float]:
	var result: Array[float] = []
	var sources: Array = vision_sources.get(cell, [])
	for corner in DIAMOND_CORNERS:
		var strength := 0.0
		for source: Vector3 in sources:
			var distance := (Vector2(cell) + corner).distance_to(Vector2(source.x, source.y))
			var fade_start := source.z - VISION_FADE_TILES
			strength = maxf(strength, clampf(1.0 - (distance - fade_start) / (VISION_FADE_TILES + 0.5), 0.0, 1.0))
		result.append(strength)
	return result


func _object_blocks_movement(cell: Vector2i) -> bool:
	var map_object := gate_objects.get(cell) as GateObject
	return map_object != null and map_object.definition != null and map_object.definition.blocks_movement


func _is_walkable_type(tile_type: String) -> bool:
	var definition := _terrain_definition(tile_type)
	return definition != null and definition.walkable


func _is_diggable_type(tile_type: String) -> bool:
	var definition := _terrain_definition(tile_type)
	return definition != null and definition.diggable


func _terrain_definition(tile_type: String) -> TerrainDefinition:
	return terrain_definitions.get(StringName(tile_type)) as TerrainDefinition


func _set_tile_type(cell: Vector2i, tile_type: String) -> void:
	cells[cell] = tile_type
	grid.invalidate_around(cell)
	dig_assignment_failed = false
	var definition := _terrain_definition(tile_type)
	if definition != null:
		level_tiles.set_cell(cell, 0, definition.atlas_coords)


func _draw_interface(view_size: Vector2) -> void:
	var inverse_zoom := 1.0 / zoom_level
	var canvas_origin := get_viewport().canvas_transform.origin
	draw_set_transform(-canvas_origin * inverse_zoom, 0.0, Vector2.ONE * inverse_zoom)
	var font: Font = ThemeDB.fallback_font
	draw_rect(Rect2(0, 0, view_size.x, 132), Color("11191f"))
	draw_string(font, Vector2(20, 34), "DRAGON ISLAND", HORIZONTAL_ALIGNMENT_LEFT, -1, 24, Color("f1dfbd"))
	draw_string(font, Vector2(20, 57), "%s  /  DAY 1" % level_display_name.to_upper(), HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color("9da99d"))
	var instructions := "Select the Magic Mole or Goblin. Click open ground to move; click it again to deselect. The Mole can dig selected rock."
	if mole_token.is_dead:
		instructions = "The Magic Mole is defeated. Select the Goblin to continue."
	elif not mole_present:
		instructions = "Waiting for a Magic Mole to arrive from the Denizen Gate..."
	var halfling_waiting := halfling_timer_started and not halfling_spawned and halfling_arrival_remaining <= 0.0
	var instructions_width := view_size.x - 670.0 if halfling_waiting else -1.0
	draw_string(font, Vector2(20, 78), instructions, HORIZONTAL_ALIGNMENT_LEFT, instructions_width, 14, Color("d5d3c6"))
	if halfling_waiting:
		draw_string(font, Vector2(view_size.x - 650, 78), "Halfling waiting: reveal a clear tile beside its Gate.", HORIZONTAL_ALIGNMENT_RIGHT, 630, 14, Color("ffd166"))

	_draw_button(Rect2(20, 88, 116, 32), "PAUSE" if not paused else "RESUME", paused)
	_draw_button(Rect2(146, 88, 124, 32), "Speed: %.0fx" % speed_options[speed_index], false)
	_draw_button(Rect2(280, 88, 36, 32), "-", false)
	_draw_button(Rect2(322, 88, 36, 32), "+", false)
	draw_string(
		font,
		Vector2(368, 109),
		"Zoom %d%% | Pan: drag | Escape to deselect"
		% roundi(zoom_level * 100.0),
		HORIZONTAL_ALIGNMENT_LEFT,
		-1,
		13,
		Color("b5c0b7")
	)
	_draw_button(Rect2(700, 88, 96, 32), "Reset view", false)

	_draw_creature_panel(font, view_size)

	var footer := Rect2(0, view_size.y - 48, view_size.x, 48)
	draw_rect(footer, Color("11191f"))
	draw_string(font, Vector2(20, view_size.y - 19), status_text, HORIZONTAL_ALIGNMENT_LEFT, view_size.x - 240, 14, Color("e8ddc7"))
	draw_string(font, Vector2(view_size.x - 190, view_size.y - 19), "Glow crystal: %d" % glow_crystals, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color("8fe1df"))
	if not game_outcome.is_empty():
		var panel := Rect2(view_size.x * 0.5 - 230.0, view_size.y * 0.5 - 54.0, 460.0, 108.0)
		draw_rect(panel, Color("11191f"))
		draw_rect(panel, Color("e8ddc7"), false, 2.0)
		draw_string(font, panel.position + Vector2(22, 43), game_outcome, HORIZONTAL_ALIGNMENT_CENTER, panel.size.x - 44, 22, Color("f1dfbd"))
		draw_string(font, panel.position + Vector2(22, 76), "The encounter is over.", HORIZONTAL_ALIGNMENT_CENTER, panel.size.x - 44, 15, Color("b5c0b7"))
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)


func _creature_panel_rect(view_size: Vector2) -> Rect2:
	return Rect2(view_size.x - 236.0, 144.0, 216.0, 196.0)


func _has_info_panel() -> bool:
	return selected_creature != null or _inspected_object_valid()


func _inspected_object_valid() -> bool:
	return inspected_object != null and is_instance_valid(inspected_object)


func _draw_creature_panel(font: Font, view_size: Vector2) -> void:
	if _inspected_object_valid():
		_draw_object_panel(font, view_size)
		return
	if selected_creature == null or not is_instance_valid(selected_creature):
		return
	var token := selected_creature
	var panel := _creature_panel_rect(view_size)
	draw_rect(panel, Color(0.067, 0.098, 0.122, 0.92))
	draw_rect(panel, Color("84938a"), false, 1.0)
	var faction_color := Color("75a7ff") if token.definition.faction == &"denizen" else Color("f2e8d5")
	var header_width := panel.size.x - 28.0
	if token.definition.portrait != null:
		header_width -= 64.0
		var portrait_rect := Rect2(
			panel.position + Vector2(panel.size.x - 62.0, 4.0),
			Vector2(56.0, 56.0)
		)
		draw_texture_rect(token.definition.portrait, portrait_rect, false)
	draw_string(font, panel.position + Vector2(14, 28), _creature_label(token), HORIZONTAL_ALIGNMENT_LEFT, header_width, 18, Color("f1dfbd"))
	draw_string(font, panel.position + Vector2(14, 47), String(token.definition.faction).capitalize(), HORIZONTAL_ALIGNMENT_LEFT, header_width, 12, faction_color)

	draw_string(font, panel.position + Vector2(panel.size.x - 14 - 110, 47), _creature_state_text(token), HORIZONTAL_ALIGNMENT_RIGHT, 110, 12, Color("e8ddc7"))
	var health_fraction := clampf(token.current_health / token.stats.max_health, 0.0, 1.0)
	var energy := 1.0 - token.fatigue
	var food := 1.0 - token.hunger
	_draw_panel_bar(font, panel, 62.0, "Health", health_fraction, "%d%%" % ceili(health_fraction * 100.0), Color("75ed72"), false, health_fraction <= CreatureToken.CRITICAL_FRACTION)
	_draw_panel_bar(font, panel, 98.0, "Energy", energy, "%d%%" % roundi(energy * 100.0), Color("8fa7e8"), false, energy <= CreatureToken.CRITICAL_FRACTION)
	_draw_panel_bar(font, panel, 134.0, "Food", food, "%d%%" % roundi(food * 100.0), Color("e8b06a"), false, food <= CreatureToken.CRITICAL_FRACTION)
	draw_string(font, panel.position + Vector2(14, 184), "Level %d" % token.experience_level, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color("e8ddc7"))
	draw_string(font, panel.position + Vector2(panel.size.x - 14 - 90, 184), "XP not tracked", HORIZONTAL_ALIGNMENT_RIGHT, 90, 11, Color("84938a"))


func _creature_state_text(token: CreatureToken) -> String:
	if token.is_sleeping:
		return "Sleeping"
	if token == mole_token and active_dig_cell != NO_CELL:
		return "Digging"
	if not token.rest_active and (token.needs_energy_rest() or token.needs_health_rest()):
		var blocker := _rest_blocker(token)
		if not blocker.is_empty():
			return blocker
	match token.behaviour_action:
		CreatureBrain.Action.REST:
			return "Going to rest"
		CreatureBrain.Action.EAT:
			return "Seeking food"
		CreatureBrain.Action.ATTACK:
			return "Attacking"
		CreatureBrain.Action.CHASE:
			return "Chasing"
		CreatureBrain.Action.FLEE:
			return "Fleeing"
	if token.manual_order_active or (token == mole_token and manual_move_active):
		return "Moving"
	if not token.waypoints.is_empty():
		return "Wandering"
	return "Idle"


# Why a creature that wants to rest is not resting, for the panel.
func _rest_blocker(token: CreatureToken) -> String:
	if token.stats.lair_type == &"":
		return ""
	if not _detect_enemies(token).is_empty():
		return "Can't rest: enemy"
	if token.hunger >= CreatureBrain.STARVING_HUNGER:
		return "Can't rest: starving"
	if token.lair_retry_remaining > 0.0:
		return "Can't rest: no lair"
	return ""


func _draw_object_panel(font: Font, view_size: Vector2) -> void:
	var panel := _creature_panel_rect(view_size)
	draw_rect(panel, Color(0.067, 0.098, 0.122, 0.92))
	draw_rect(panel, Color("84938a"), false, 1.0)
	var lines: Array[String] = []
	var title := ""
	var kind := ""
	var lair := inspected_object as LairObject
	var food := inspected_object as FoodObject
	if lair != null:
		title = String(lair.definition.id).capitalize().replace("_", " ")
		kind = "Lair"
		var occupant := lair.occupant
		if occupant != null and is_instance_valid(occupant) and not occupant.is_dead:
			lines.append("Occupied by %s" % _creature_label(occupant))
			lines.append("Sleeping" if occupant.is_sleeping else "Reserved, not yet arrived")
			lines.append("Will not fade while in use")
		else:
			lines.append("Vacant")
			lines.append("Fades in %d s" % ceili(lair.definition.fade_seconds - lair.vacant_seconds))
		lines.append("Used by: %s" % String(lair.definition.lair_type).capitalize().replace("_", " "))
		lines.append("Size: %.2f m" % lair.definition.size_m)
	elif food != null:
		title = String(food.definition.id).capitalize()
		kind = "Food"
		lines.append("Restores %d%% food" % roundi(food.definition.nutrition * 100.0))
		lines.append("Spreads again in %d s" % ceili(maxf(food.spread_remaining, 0.0)))
		lines.append("Grows within %d tiles of %s" % [food.definition.water_reach_cells, String(food.definition.grows_near_terrain)])
	draw_string(font, panel.position + Vector2(14, 28), title, HORIZONTAL_ALIGNMENT_LEFT, panel.size.x - 28, 18, Color("f1dfbd"))
	draw_string(font, panel.position + Vector2(14, 47), kind, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("b5c0b7"))
	for index in lines.size():
		draw_string(font, panel.position + Vector2(14, 72.0 + index * 22.0), lines[index], HORIZONTAL_ALIGNMENT_LEFT, panel.size.x - 28, 13, Color("e8ddc7"))


func _draw_panel_bar(
	font: Font, panel: Rect2, top: float, label: String, fraction: float, value_text: String, color: Color, placeholder := false, critical := false
) -> void:
	var origin := panel.position + Vector2(14, top)
	var flash := critical and CreatureToken.flash_on()
	if critical:
		color = Color("ff3b30") if flash else Color("8f1d18")
	draw_string(font, origin + Vector2(0, 10), label, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, Color("ff6b60") if flash else Color("b5c0b7"))
	var bar := Rect2(origin + Vector2(0, 16), Vector2(panel.size.x - 28, 8))
	draw_rect(bar, Color("172027"))
	if not placeholder:
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(fraction, 0.0, 1.0), bar.size.y)), color)
	draw_rect(bar, Color("ff3b30") if flash else Color("84938a"), false, 1.0)
	draw_string(font, origin + Vector2(panel.size.x - 28 - 110, 10), value_text, HORIZONTAL_ALIGNMENT_RIGHT, 110, 11, Color("84938a") if placeholder else Color("e8ddc7"))


func _draw_button(rect: Rect2, label: String, active: bool) -> void:
	var fill := Color("795f43") if active else Color("29363b")
	draw_rect(rect, fill)
	draw_rect(rect, Color("84938a"), false, 1.0)
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(10, 21), label, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 16, 13, Color("f2e8d5"))


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		if event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
			if selected_creature != null or inspected_object != null:
				_deselect_creature()
				_sync_creature_layer()
				queue_redraw()
			get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion:
		if left_press_pending:
			if (
				not left_press_was_dragged
				and event.position.distance_to(left_press_start_position) >= PAN_DRAG_THRESHOLD
			):
				left_press_was_dragged = true
				if left_press_can_pan:
					view_offset += event.position - left_press_start_position
					_update_canvas_transform()
			elif left_press_was_dragged and left_press_can_pan:
				view_offset += event.relative
				_update_canvas_transform()
		elif is_middle_panning:
			view_offset += event.relative
			_update_canvas_transform()
		return
	if not (event is InputEventMouseButton):
		return
	if event.button_index == MOUSE_BUTTON_MIDDLE:
		is_middle_panning = event.pressed
		return
	if event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_UP:
		_zoom_at(zoom_level * ZOOM_FACTOR, event.position)
		return
	if event.pressed and event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		_zoom_at(zoom_level / ZOOM_FACTOR, event.position)
		return
	if event.button_index != MOUSE_BUTTON_LEFT:
		return
	if event.pressed:
		left_press_pending = true
		left_press_was_dragged = false
		left_press_can_pan = _can_pan_from(event.position)
		left_press_start_position = event.position
		return
	if left_press_pending:
		var was_dragged := left_press_was_dragged
		left_press_pending = false
		left_press_was_dragged = false
		left_press_can_pan = false
		if not was_dragged:
			_handle_left_click(event.position)


func _can_pan_from(screen_position: Vector2) -> bool:
	if screen_position.y < 132.0:
		return false
	if screen_position.y > get_viewport_rect().size.y - 48.0:
		return false
	if _has_info_panel() and _creature_panel_rect(get_viewport_rect().size).has_point(screen_position):
		return false
	return true


func _handle_left_click(click: Vector2) -> void:
	if Rect2(20, 88, 116, 32).has_point(click):
		paused = not paused
		status_text = "Time is paused." if paused else "Time is running."
		queue_redraw()
		return
	if Rect2(146, 88, 124, 32).has_point(click):
		speed_index = (speed_index + 1) % speed_options.size()
		status_text = "Simulation speed set to %.0fx." % speed_options[speed_index]
		queue_redraw()
		return
	if Rect2(280, 88, 36, 32).has_point(click):
		_zoom_at(zoom_level / ZOOM_FACTOR, get_viewport_rect().size * 0.5)
		return
	if Rect2(322, 88, 36, 32).has_point(click):
		_zoom_at(zoom_level * ZOOM_FACTOR, get_viewport_rect().size * 0.5)
		return
	if Rect2(700, 88, 96, 32).has_point(click):
		zoom_level = DEFAULT_ZOOM
		view_offset = Vector2.ZERO
		_update_canvas_transform()
		return
	if _has_info_panel() and _creature_panel_rect(get_viewport_rect().size).has_point(click):
		return
	if not game_outcome.is_empty():
		return
	var world_click := get_viewport().canvas_transform.affine_inverse() * click
	var clicked_creature := _creature_at_position(world_click)
	if clicked_creature != null:
		if selected_creature == clicked_creature:
			_deselect_creature()
		else:
			_select_creature(clicked_creature)
		_sync_creature_layer()
		queue_redraw()
		return
	var clicked_object := _object_at_position(world_click) if selected_creature == null else null
	if clicked_object != null:
		_inspect_object(null if clicked_object == inspected_object else clicked_object)
		queue_redraw()
		return
	if selected_creature == null:
		status_text = "Select the Magic Mole or Goblin before giving it an order."
		queue_redraw()
		return
	if click.y > get_viewport_rect().size.y - 48:
		return

	var cell := grid.screen_to_cell(world_click)
	if not grid.inside_map(cell):
		return
	if not explored_cells.has(cell):
		status_text = "That tile is unexplored. Move the selected Denizen closer to reveal it."
		queue_redraw()
		return
	var tile_type: String = cells.get(cell, "rock") if visible_cells.has(cell) else remembered_cells.get(cell, "rock")
	if tile_type == "void":
		return
	if _is_diggable_type(tile_type) and selected_creature == mole_token and mole_definition.can_dig:
		_toggle_dig_order(cell)
	elif _is_diggable_type(tile_type):
		status_text = "%s cannot dig. Click open ground to move it." % _creature_label(selected_creature)
	elif tile_type == "water" and not selected_creature.stats.can_traverse_water:
		status_text = "%s cannot enter water." % _creature_label(selected_creature)
	elif not _is_walkable_type(tile_type) and tile_type != "water":
		status_text = "%s cannot be dug." % tile_type.capitalize()
	elif selected_creature == mole_token:
		_move_mole_to(cell, world_click)
	else:
		_move_combat_creature_to(selected_creature, cell, world_click)
	queue_redraw()


func _object_at_position(point: Vector2) -> Node2D:
	var best: Node2D
	var best_distance := INF
	for lair in lair_objects:
		var reach := maxf(14.0, lair.definition.size_m * TILE_WIDTH * 0.5 * 1.2)
		var distance := point.distance_to(lair.global_position)
		if lair.visible and distance <= reach and distance < best_distance:
			best = lair
			best_distance = distance
	for food in food_objects:
		var distance := point.distance_to(food.global_position + Vector2(0.0, -5.0))
		if food.visible and distance <= 11.0 and distance < best_distance:
			best = food
			best_distance = distance
	return best


func _inspect_object(target: Node2D) -> void:
	_set_inspected(target)
	if target != null:
		status_text = "Inspecting a %s." % String((target as Object).get("definition").id).replace("_", " ")


func _set_inspected(target: Node2D) -> void:
	if _inspected_object_valid():
		inspected_object.set("inspected", false)
		inspected_object.queue_redraw()
	inspected_object = target
	if target != null:
		target.set("inspected", true)
		target.queue_redraw()


func _select_creature(token: CreatureToken) -> void:
	_set_inspected(null)
	selected_creature = token
	tracked_creature = token if token.definition.faction == &"denizen" else null
	status_text = "%s selected. Click open ground to move it." % _creature_label(token)


func _deselect_creature() -> void:
	var previous := selected_creature
	_set_inspected(null)
	selected_creature = null
	tracked_creature = null
	if previous != null:
		status_text = "%s deselected." % _creature_label(previous)


func _update_camera_tracking(delta: float) -> void:
	if tracked_creature == null:
		return
	if not is_instance_valid(tracked_creature) or tracked_creature.is_dead:
		tracked_creature = null
		return
	var view_size := get_viewport_rect().size
	var center := view_size * 0.5
	var half_deadzone_width := view_size.x * TRACKING_DEADZONE_WIDTH_RATIO * 0.5
	var half_deadzone_height := view_size.y * TRACKING_DEADZONE_HEIGHT_RATIO * 0.5
	var safe_top := minf(maxf(center.y - half_deadzone_height, TRACKING_TOP_UI_MARGIN), center.y)
	var safe_bottom := maxf(
		minf(center.y + half_deadzone_height, view_size.y - TRACKING_BOTTOM_UI_MARGIN),
		center.y
	)
	var safe_rect := Rect2(
		Vector2(center.x - half_deadzone_width, safe_top),
		Vector2(half_deadzone_width * 2.0, safe_bottom - safe_top)
	)
	var screen_position := get_viewport().canvas_transform * tracked_creature.global_position
	var desired_position := Vector2(
		clampf(screen_position.x, safe_rect.position.x, safe_rect.end.x),
		clampf(screen_position.y, safe_rect.position.y, safe_rect.end.y)
	)
	var correction := desired_position - screen_position
	if correction.is_zero_approx():
		return
	var pan_speed := maxf(
		MIN_TRACKING_PAN_SPEED,
		tracked_creature.stats.run_speed * speed_options[speed_index] * zoom_level * 1.5
	)
	view_offset += correction.normalized() * minf(correction.length(), pan_speed * delta)
	_update_canvas_transform()


func _zoom_at(requested_zoom: float, screen_position: Vector2) -> void:
	var next_zoom := clampf(requested_zoom, MIN_ZOOM, MAX_ZOOM)
	if is_equal_approx(next_zoom, zoom_level):
		return
	var center := get_viewport_rect().size * 0.5
	var world_position := get_viewport().canvas_transform.affine_inverse() * screen_position
	zoom_level = next_zoom
	view_offset = screen_position - center - (world_position - center) * zoom_level
	_update_canvas_transform()


func _update_canvas_transform() -> void:
	grid.refresh_view_size()
	var center := get_viewport_rect().size * 0.5
	var origin := center * (1.0 - zoom_level) + view_offset
	get_viewport().canvas_transform = Transform2D(
		Vector2(zoom_level, 0.0),
		Vector2(0.0, zoom_level),
		origin
	)
	queue_redraw()


func _creature_at_position(point: Vector2) -> CreatureToken:
	if (
		mole_present
		and not mole_token.is_dead
		and point.distance_to(mole_token.global_position) <= _creature_click_radius(mole_token)
	):
		return mole_token
	for token in creature_tokens:
		if token.is_dead or token.definition.faction != &"denizen" or not token.visible:
			continue
		if point.distance_to(token.global_position) <= _creature_click_radius(token):
			return token
	return null


func _creature_click_radius(token: CreatureToken) -> float:
	return maxf(MIN_CREATURE_CLICK_RADIUS, token.physical_radius_pixels + CREATURE_CLICK_PADDING)


func _move_combat_creature_to(
	token: CreatureToken, destination: Vector2i, destination_position: Vector2
) -> void:
	var target_position := _available_position_in_cell(token, destination, destination_position)
	if not target_position.is_finite():
		status_text = "That tile has no safe position for %s." % _creature_label(token)
		return
	if token.global_position.distance_to(target_position) < 1.0:
		status_text = "%s is already there." % _creature_label(token)
		return
	token.manual_order_active = true
	token.movement_speed = token.stats.run_speed
	token.replan_count = 0
	status_text = "%s is planning a route." % _creature_label(token)
	navigator.request_route(
		token,
		destination,
		target_position,
		func(route: Array[Vector2]) -> void:
			if route.is_empty():
				token.manual_order_active = false
				status_text = "That tile is not reachable by %s." % _creature_label(token)
				return
			token.waypoints = route
			status_text = "%s is moving to the selected position." % _creature_label(token)
	)


func _available_position_in_cell(
	token: CreatureToken, cell: Vector2i, preferred_position: Vector2
) -> Vector2:
	for candidate in _position_candidates_in_cell(cell, preferred_position):
		if grid.screen_to_cell(candidate) != cell:
			continue
		if (
			navigator.has_room_for_creature(token, candidate)
			and navigator.grid_of(token).has_terrain_clearance(candidate, token.physical_radius_pixels)
		):
			return candidate
	return Vector2.INF


func _position_candidates_in_cell(cell: Vector2i, preferred_position: Vector2) -> Array[Vector2]:
	var center := grid.cell_to_screen(cell)
	var candidates: Array[Vector2] = [preferred_position]
	for offset in CREATURE_CELL_OFFSETS:
		var candidate := center + offset
		if not candidates.has(candidate):
			candidates.append(candidate)
	return candidates


func _toggle_dig_order(cell: Vector2i) -> void:
	_stop_mole_idle_wander()
	if dig_orders.has(cell):
		dig_orders.erase(cell)
		dig_assignment_failed = false
		if dig_assignment_pending:
			_cancel_dig_assignment()
		if active_dig_cell == cell:
			active_dig_cell = NO_CELL
			dig_progress = 0.0
			mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)
			mole_token.waypoints.clear()
		status_text = "Dig order removed."
		if active_dig_cell == NO_CELL and not manual_move_active and not move_into_dug_cell:
			_assign_next_dig()
		return

	dig_orders.append(cell)
	dig_assignment_failed = false
	if dig_assignment_pending:
		_cancel_dig_assignment()
	status_text = "Dig order placed. The Magic Mole will work only on selected rock."
	if active_dig_cell == NO_CELL and not manual_move_active and not move_into_dug_cell:
		_assign_next_dig()


func _move_mole_to(cell: Vector2i, destination_position: Vector2) -> void:
	if not navigator.grid_of(mole_token).is_walkable(cell):
		return
	_stop_mole_idle_wander()
	var target_position := _available_position_in_cell(mole_token, cell, destination_position)
	if not target_position.is_finite():
		status_text = "That tile has no safe position for the Magic Mole."
		return
	navigator.cancel_route_request(mole_token)
	manual_route_pending = false
	dig_assignment_pending = false
	dig_candidate_retry = false
	pending_dig_candidates.clear()
	best_dig_cell = NO_CELL
	best_dig_route.clear()
	best_dig_distance = INF
	dig_assignment_failed = false
	dig_orders.clear()
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)
	move_into_dug_cell = false
	if mole_token.global_position.distance_to(target_position) < 1.0:
		manual_move_active = false
		mole_token.waypoints.clear()
		status_text = "The Magic Mole is already there."
		return
	mole_token.waypoints.clear()
	mole_token.replan_count = 0
	mole_token.is_exiting_gate = false
	manual_move_active = true
	manual_route_pending = true
	status_text = "The Magic Mole is planning a route."
	navigator.request_route(
		mole_token,
		cell,
		target_position,
		func(route: Array[Vector2]) -> void:
			if not manual_route_pending:
				return
			manual_route_pending = false
			if route.is_empty():
				manual_move_active = false
				mole_token.waypoints.clear()
				status_text = "No safe path is available to that tile."
				return
			mole_token.waypoints = route
			status_text = "The Magic Mole is moving."
	)


# True if the creature's current terrain allows the action (see CreatureAction).
func _can_perform(token: CreatureToken, action: StringName) -> bool:
	return not grid.is_water(grid.screen_to_cell(token.global_position)) or token.stats.can_act_in_water(action)


func _cancel_active_dig() -> void:
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	dig_assignment_failed = true
	mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)


func _can_dig_from(approach: Vector2i) -> bool:
	if not navigator.grid_of(mole_token).is_walkable(approach):
		return false
	return not grid.is_water(approach) or mole_token.stats.can_act_in_water(CreatureAction.DIG)


func _assign_next_dig() -> void:
	if (
		active_dig_cell != NO_CELL
		or dig_orders.is_empty()
		or manual_move_active
		or manual_route_pending
		or move_into_dug_cell
		or dig_assignment_pending
		or dig_assignment_failed
	):
		return

	pending_dig_candidates.clear()
	for rock_cell in dig_orders:
		if cells.get(rock_cell, "rock") != "rock":
			continue
		for offset in DIG_APPROACH_DIRECTIONS:
			var approach: Vector2i = rock_cell + offset
			if not _can_dig_from(approach):
				continue
			var approach_position := _dig_approach_position(approach, rock_cell)
			if not approach_position.is_finite():
				continue
			pending_dig_candidates.append(
				{
					"rock": rock_cell,
					"approach": approach,
					"position": approach_position,
					"estimate": mole_token.global_position.distance_to(approach_position),
				}
			)

	if pending_dig_candidates.is_empty():
		status_text = "No selected rock is reachable from the Magic Mole."
		dig_assignment_failed = true
		return

	pending_dig_candidates.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool: return a["estimate"] < b["estimate"]
	)
	best_dig_cell = NO_CELL
	best_dig_route.clear()
	best_dig_distance = INF
	dig_assignment_pending = true
	dig_candidate_retry = true
	status_text = "The Magic Mole is planning a route to selected rock."


func _cancel_dig_assignment() -> void:
	navigator.cancel_route_request(mole_token)
	dig_assignment_pending = false
	dig_candidate_retry = false
	pending_dig_candidates.clear()
	best_dig_cell = NO_CELL
	best_dig_route.clear()
	best_dig_distance = INF


func _request_next_dig_candidate() -> void:
	if not dig_assignment_pending:
		return
	while not pending_dig_candidates.is_empty():
		var candidate: Dictionary = pending_dig_candidates.pop_front()
		var requested_rock_cell: Vector2i = candidate["rock"]
		if not dig_orders.has(requested_rock_cell) or cells.get(requested_rock_cell, "rock") != "rock":
			continue
		navigator.request_route(
			mole_token,
			candidate["approach"],
			candidate["position"],
			func(route: Array[Vector2]) -> void:
				if not dig_assignment_pending:
					return
				if not route.is_empty():
					var route_distance: float = _route_length(mole_token.global_position, route)
					if route_distance < best_dig_distance:
						best_dig_distance = route_distance
						best_dig_cell = requested_rock_cell
						best_dig_route = route
				if pending_dig_candidates.is_empty():
					_finish_dig_assignment()
				else:
					dig_candidate_retry = true
		)
		return
	_finish_dig_assignment()


func _finish_dig_assignment() -> void:
	dig_assignment_pending = false
	dig_candidate_retry = false
	pending_dig_candidates.clear()
	if best_dig_cell == NO_CELL or best_dig_route.is_empty():
		dig_assignment_failed = true
		status_text = "No selected rock is reachable from the Magic Mole."
		return
	active_dig_cell = best_dig_cell
	mole_token.waypoints = best_dig_route
	dig_progress = 0.0
	dig_assignment_failed = false
	status_text = "The Magic Mole is heading to the selected rock."


func _route_length(start: Vector2, waypoints: Array[Vector2]) -> float:
	var distance := 0.0
	var previous := start
	for waypoint in waypoints:
		distance += previous.distance_to(waypoint)
		previous = waypoint
	return distance


func _dig_approach_position(approach: Vector2i, rock_cell: Vector2i) -> Vector2:
	var approach_center := grid.cell_to_screen(approach)
	var toward_rock := (grid.cell_to_screen(rock_cell) - approach_center).normalized()
	for distance: float in [DIG_FACE_OFFSET, 10.0, 8.0, 6.0, 4.0, 2.0, 0.0]:
		var candidate: Vector2 = approach_center + toward_rock * distance
		if (
			grid.screen_to_cell(candidate) == approach
			and navigator.has_room_for_creature(mole_token, candidate)
			and navigator.grid_of(mole_token).has_terrain_clearance(candidate, mole_token.physical_radius_pixels)
		):
			return candidate
	return Vector2.INF


func _complete_dig() -> void:
	var dug_cell := active_dig_cell
	if dug_cell == NO_CELL or not dig_orders.has(dug_cell):
		active_dig_cell = NO_CELL
		dig_progress = 0.0
		mole_token.set_dig_animation(false, Vector2.DOWN, 0.0)
		return

	_set_tile_type(dug_cell, "open")
	_update_vision()
	dig_orders.erase(dug_cell)
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	if resource_cells.has(dug_cell):
		glow_crystals += 1
		status_text = "The Magic Mole uncovered a Glow crystal."
	else:
		status_text = "Rock cleared. Select another tile to continue."

	# The Mole steps into the newly opened cell before taking another order.
	mole_token.waypoints = [grid.cell_to_screen(dug_cell)]
	move_into_dug_cell = true


func _try_spawn_mole_from_gate() -> void:
	var gate_cell := mole_token.cell
	var exit_route: Array[Vector2] = []
	var exit_cell := _find_adjacent_open_cell(
		gate_cell, mole_token, NO_CELL, exit_route
	)
	if exit_cell == NO_CELL:
		mole_arrival_remaining = SPAWN_RETRY_SECONDS
		status_text = "The Denizen Gate needs a clear exit route for the Magic Mole to emerge."
		return

	mole_present = true
	mole_spawned = true
	mole_token.is_exiting_gate = true
	mole_token.gate_exit_start_cell = gate_cell
	mole_token.global_position = grid.cell_to_screen(gate_cell)
	mole_token.waypoints = exit_route
	_update_vision()
	status_text = "The Magic Mole is emerging from the Denizen Gate."


func _process_arrival_timers(delta: float) -> void:
	var time_step := delta * speed_options[speed_index]
	if mole_spawned and not goblin_spawned:
		goblin_arrival_remaining -= time_step
		if goblin_arrival_remaining <= 0.0:
			goblin_spawned = _try_spawn_creature_from_gate(goblin_definition)
	if not halfling_timer_started:
		var adventurer_gate_cell := _gate_cell_for_faction(&"adventurer")
		if adventurer_gate_cell != NO_CELL and explored_cells.has(adventurer_gate_cell):
			halfling_timer_started = true
			halfling_arrival_remaining = HALFLING_ARRIVAL_SECONDS
			status_text = "The Adventurer Gate is exposed. A Halfling is on the way."
	if not halfling_spawned:
		if halfling_timer_started:
			halfling_arrival_remaining -= time_step
			if halfling_arrival_remaining <= 0.0:
				halfling_spawned = _try_spawn_creature_from_gate(halfling_definition)


func _gate_cell_for_faction(faction: StringName) -> Vector2i:
	for candidate_cell in gate_objects:
		var gate := gate_objects[candidate_cell] as GateObject
		if gate.definition != null and gate.definition.faction == faction:
			return candidate_cell
	return NO_CELL


func _try_spawn_creature_from_gate(definition: CreatureDefinition) -> bool:
	if definition == null or definition.scene == null:
		return false
	var gate_cell := _gate_cell_for_faction(definition.faction)
	if gate_cell == NO_CELL:
		return false
	var token := definition.scene.instantiate() as CreatureToken
	if token == null:
		push_error("Creature scene for %s does not use CreatureToken." % definition.id)
		return false
	token.initialize(definition, gate_cell, PIXELS_PER_METER)
	token.global_position = grid.cell_to_screen(gate_cell)
	var preferred_exit_cell := NO_CELL
	if (
		mole_present
		and not mole_token.is_dead
		and definition.faction == mole_token.definition.faction
	):
		preferred_exit_cell = grid.screen_to_cell(mole_token.global_position)
	var exit_route: Array[Vector2] = []
	var exit_cell := _find_adjacent_open_cell(
		gate_cell, token, preferred_exit_cell, exit_route
	)
	if exit_cell == NO_CELL:
		token.free()
		var label := "Goblin" if definition.id == &"goblin" else "Halfling"
		status_text = "The %s is waiting for a clear exit route beside its Gate." % label
		if definition.id == &"goblin":
			goblin_arrival_remaining = SPAWN_RETRY_SECONDS
		else:
			halfling_arrival_remaining = SPAWN_RETRY_SECONDS
		return false
	if definition.faction == &"adventurer" and not visible_cells.has(exit_cell):
		token.free()
		halfling_arrival_remaining = SPAWN_RETRY_SECONDS
		status_text = "The Halfling is waiting for a visible exit route beside its Gate."
		return false
	$Level/Creatures.add_child(token)
	token.cell = gate_cell
	token.global_position = grid.cell_to_screen(gate_cell)
	token.waypoints = exit_route
	token.is_exiting_gate = true
	token.gate_exit_start_cell = gate_cell
	token.set_state(token.global_position, visible_cells.has(exit_cell), false)
	creature_tokens.append(token)
	navigator.update_creature_bucket(token)
	_update_vision()
	var label := "Goblin" if definition.id == &"goblin" else "Halfling"
	status_text = "The %s is emerging from the %s Gate." % [label, "Denizen" if definition.faction == &"denizen" else "Adventurer"]
	return true


func _process_combat_creatures(delta: float) -> void:
	var time_step := delta * speed_options[speed_index]
	for token in creature_tokens:
		token.is_moving = false
		if token.is_dead:
			continue
		if token.is_exiting_gate:
			# Emerging from a Gate does not depend on what the player can see.
			token.attack_cooldown_remaining = maxf(0.0, token.attack_cooldown_remaining - time_step)
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			if token.waypoints.is_empty():
				token.is_exiting_gate = false
				token.gate_exit_start_cell = NO_CELL
			continue
		token.attack_cooldown_remaining = maxf(0.0, token.attack_cooldown_remaining - time_step)
		if token.manual_order_active and _wants_rest(token):
			# Needing rest outranks a player order.
			token.manual_order_active = false
			token.waypoints.clear()
			navigator.cancel_route_request(token)
		if token.manual_order_active:
			_end_rest(token)
			brain.reset_idle_behavior(token)
			token.target_memory_remaining = 0.0
			token.combat_target_id = 0
			token.combat_target_cell = NO_CELL
			token.last_known_route_cell = NO_CELL
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			continue
		token.lair_retry_remaining = maxf(0.0, token.lair_retry_remaining - time_step)
		var decision := brain.decide(token, time_step)
		if decision.action != CreatureBrain.Action.REST and token.rest_active:
			_end_rest(token)
		match decision.action:
			CreatureBrain.Action.REST:
				_begin_behaviour(token, decision.action)
				_rest_in_lair(token)
			CreatureBrain.Action.ATTACK:
				_begin_behaviour(token, decision.action)
				token.combat_target_id = decision.target.get_instance_id()
				token.combat_target_cell = decision.target.cell
				token.waypoints.clear()
				navigator.cancel_route_request(token)
				if token.attack_cooldown_remaining <= 0.0 and _can_perform(token, CreatureAction.MELEE):
					_perform_attack(token, decision.target)
			CreatureBrain.Action.CHASE:
				_begin_behaviour(token, decision.action)
				if decision.target != null:
					_chase_target(token, decision.target)
				elif decision.destination != NO_CELL:
					_chase_last_seen_target(token, decision.destination)
			CreatureBrain.Action.FLEE:
				_begin_behaviour(token, decision.action)
				token.last_known_route_cell = NO_CELL
				if decision.destination != NO_CELL:
					_start_route_to_cell(token, decision.destination, token.stats.run_speed)
			CreatureBrain.Action.EAT:
				_begin_behaviour(token, decision.action)
				_seek_food(token, decision.food)
			CreatureBrain.Action.IDLE:
				# A chase or flight ends when nothing is left to chase or flee from.
				if (
					decision.stop_movement
					or (
						token.behaviour_action
						in [CreatureBrain.Action.CHASE, CreatureBrain.Action.FLEE, CreatureBrain.Action.ATTACK, CreatureBrain.Action.EAT]
					)
				):
					token.waypoints.clear()
					navigator.cancel_route_request(token)
					token.combat_target_id = 0
					token.combat_target_cell = NO_CELL
					token.last_known_route_cell = NO_CELL
				_begin_behaviour(token, decision.action)
				if decision.destination != NO_CELL:
					_start_route_to_cell(token, decision.destination, token.stats.walk_speed)
		if not token.waypoints.is_empty():
			_advance_creature(token, time_step)


func _begin_behaviour(token: CreatureToken, action: int) -> void:
	token.behaviour_action = action


func _start_route_to_cell(token: CreatureToken, destination: Vector2i, speed: float) -> void:
	var target_position := _available_position_in_cell(
		token, destination, grid.cell_to_screen(destination)
	)
	if not target_position.is_finite():
		return
	token.waypoints.clear()
	token.movement_speed = speed
	navigator.request_route(
		token,
		destination,
		target_position,
		func(route: Array[Vector2]) -> void: token.waypoints = route
	)


func _chase_target(token: CreatureToken, target: CreatureToken) -> void:
	token.movement_speed = token.stats.run_speed
	token.last_known_route_cell = NO_CELL
	var target_id := target.get_instance_id()
	if (
		token.combat_target_id == target_id
		and token.combat_target_cell == target.cell
		and (not token.waypoints.is_empty() or navigator.has_route_request(token))
	):
		return
	token.combat_target_id = target_id
	token.combat_target_cell = target.cell
	var destination := _approach_cell(token, target)
	token.waypoints.clear()
	navigator.cancel_route_request(token)
	if destination == NO_CELL:
		return
	if destination == token.cell:
		var approach_position := _combat_approach_position(token, target, destination)
		if approach_position.is_finite() and token.global_position.distance_to(approach_position) > 1.0:
			token.waypoints = [approach_position]
		return
	_start_route_to_cell(token, destination, token.stats.run_speed)


func _chase_last_seen_target(token: CreatureToken, destination: Vector2i) -> void:
	token.movement_speed = token.stats.run_speed
	if token.cell == destination:
		token.target_memory_remaining = 0.0
		return
	if (
		token.last_known_route_cell == destination
		and (not token.waypoints.is_empty() or navigator.has_route_request(token))
	):
		return
	token.waypoints.clear()
	navigator.cancel_route_request(token)
	token.last_known_route_cell = destination
	var target_position := _available_position_in_cell(
		token, destination, grid.cell_to_screen(destination)
	)
	if not target_position.is_finite():
		token.target_memory_remaining = 0.0
		return
	navigator.request_route(
		token,
		destination,
		target_position,
		func(route: Array[Vector2]) -> void:
			token.waypoints = route
			if route.is_empty():
				token.target_memory_remaining = 0.0
	)


func _advance_creature(token: CreatureToken, delta: float) -> void:
	if token.visible:
		navigator.advance_along_waypoints(token, token.waypoints, delta, token.movement_speed)
	else:
		_advance_hidden_creature(token, delta)
	var new_cell := grid.screen_to_cell(token.global_position)
	if new_cell != token.cell and navigator.grid_of(token).is_walkable(new_cell):
		token.cell = new_cell
		vision_dirty = true
	if token.manual_order_active and token.waypoints.is_empty():
		token.manual_order_active = false
		if token == selected_creature:
			status_text = "%s reached the selected position." % _creature_label(token)


# Creatures the player cannot see still follow their routes at their real speed,
# but without steering or creature avoidance, so they arrive on time cheaply.
func _advance_hidden_creature(token: CreatureToken, delta: float) -> void:
	var remaining_distance := token.movement_speed * delta * navigator.terrain_speed_multiplier(token)
	while remaining_distance > 0.0 and not token.waypoints.is_empty():
		var offset: Vector2 = token.waypoints[0] - token.global_position
		var distance := offset.length()
		if distance <= remaining_distance:
			token.global_position = token.waypoints.pop_front()
			remaining_distance -= distance
		else:
			token.global_position += offset / distance * remaining_distance
			remaining_distance = 0.0
	navigator.update_creature_bucket(token)


func _register_scene_food() -> void:
	var decorations := get_node_or_null("Level/Decorations")
	if decorations == null:
		return
	for child in decorations.get_children():
		var food := child as FoodObject
		if food == null or food.definition == null:
			continue
		var local_position := object_layer.to_local(food.global_position)
		var food_cell := object_layer.local_to_map(local_position)
		var offset := local_position - object_layer.map_to_local(food_cell)
		food.global_position = grid.cell_to_screen(food_cell) + offset
		food.cell = food_cell
		food.reset_spread_timer()
		food.hide()
		food_objects.append(food)


func _spawn_food(definition: FoodDefinition, world_position: Vector2) -> FoodObject:
	var food := definition.scene.instantiate() as FoodObject
	if food == null:
		push_error("Food scene for %s does not use FoodObject." % definition.id)
		return null
	food.definition = definition
	$Level/Decorations.add_child(food)
	food.global_position = world_position
	food.cell = grid.screen_to_cell(world_position)
	food.reset_spread_timer()
	food.visible = visible_cells.has(food.cell)
	food_objects.append(food)
	return food


func _process_food(time_step: float) -> void:
	_process_spontaneous_food(time_step)
	for food in food_objects.duplicate():
		food.spread_remaining -= time_step
		if food.spread_remaining > 0.0:
			continue
		food.reset_spread_timer()
		_try_spread_food(food)


func _process_spontaneous_food(time_step: float) -> void:
	if not spontaneous_food_enabled:
		return
	# Scanning the map is costly, so roll in batches of about a second.
	spontaneous_food_elapsed += time_step
	if spontaneous_food_elapsed < SPONTANEOUS_FOOD_INTERVAL:
		return
	time_step = spontaneous_food_elapsed
	spontaneous_food_elapsed = 0.0
	for definition: Variant in ELEMENT_CATALOG.objects:
		var food_definition: FoodDefinition = definition as FoodDefinition
		if food_definition == null or food_definition.spontaneous_seconds_average <= 0.0:
			continue
		var eligible := _spontaneous_food_cells(food_definition)
		# Each eligible tile independently has a 1 in average-seconds chance per second.
		var expected: float = float(spontaneous_food_expected.get(food_definition.id, 0.0))
		expected += eligible.size() * time_step / food_definition.spontaneous_seconds_average
		while expected > 0.0 and not eligible.is_empty():
			if randf() < minf(expected, 1.0):
				var index := randi_range(0, eligible.size() - 1)
				_spawn_spontaneous_food(food_definition, eligible[index])
				eligible.remove_at(index)
			expected -= 1.0
		spontaneous_food_expected[food_definition.id] = maxf(expected, 0.0) if not eligible.is_empty() else 0.0


# Open ground directly beside water that holds no food yet, while under the population cap.
func _spontaneous_food_cells(definition: FoodDefinition) -> Array[Vector2i]:
	var result: Array[Vector2i] = []
	var count := 0
	var occupied := {}
	for food in food_objects:
		occupied[food.cell] = true
		if food.definition == definition:
			count += 1
	if count >= definition.max_count:
		return result
	var seen := {}
	for cell in cells:
		if cells[cell] != String(definition.grows_near_terrain):
			continue
		for x_offset in range(-1, 2):
			for y_offset in range(-1, 2):
				var shore: Vector2i = cell + Vector2i(x_offset, y_offset)
				if seen.has(shore) or occupied.has(shore):
					continue
				seen[shore] = true
				if grid.is_walkable(shore) and not _object_blocks_movement(shore):
					result.append(shore)
	return result


func _spawn_spontaneous_food(definition: FoodDefinition, cell: Vector2i) -> void:
	for attempt in 6:
		var offset := Vector2(randf_range(-12.0, 12.0), randf_range(-6.0, 6.0))
		var candidate := grid.cell_to_screen(cell) + offset
		if grid.screen_to_cell(candidate) == cell and _can_grow_food_at(definition, candidate):
			_spawn_food(definition, candidate)
			return


func _try_spread_food(parent: FoodObject) -> void:
	var definition := parent.definition
	var count := 0
	for food in food_objects:
		if food.definition == definition:
			count += 1
	if count >= definition.max_count:
		return
	var reach := definition.spread_radius_cells * TILE_WIDTH * 0.5
	for attempt in FOOD_SPREAD_ATTEMPTS:
		var angle := randf() * TAU
		var distance := randf_range(minf(definition.min_spacing_pixels, reach), reach)
		var candidate := parent.global_position + Vector2(cos(angle), sin(angle) * 0.5) * distance
		if _can_grow_food_at(definition, candidate):
			_spawn_food(definition, candidate)
			return


func _can_grow_food_at(definition: FoodDefinition, world_position: Vector2) -> bool:
	var food_cell := grid.screen_to_cell(world_position)
	if (
		not grid.inside_map(food_cell)
		or not grid.is_walkable(food_cell)
		or _object_blocks_movement(food_cell)
		or not grid.has_terrain_clearance(world_position, 3.0)
		or not _is_terrain_near(food_cell, definition.grows_near_terrain, definition.water_reach_cells)
	):
		return false
	var minimum_squared := definition.min_spacing_pixels * definition.min_spacing_pixels
	for food in food_objects:
		if food.global_position.distance_squared_to(world_position) < minimum_squared:
			return false
	return true


func _is_terrain_near(cell: Vector2i, terrain_id: StringName, reach: int) -> bool:
	for x_offset in range(-reach, reach + 1):
		for y_offset in range(-reach, reach + 1):
			if cells.get(cell + Vector2i(x_offset, y_offset), "void") == String(terrain_id):
				return true
	return false


func _find_food_for(token: CreatureToken) -> FoodObject:
	var best: FoodObject
	var best_distance := float(token.stats.food_search_radius_cells) * TILE_WIDTH
	for food in food_objects:
		if not token.stats.diet.has(food.definition.id):
			continue
		var distance := token.global_position.distance_to(food.global_position)
		if distance >= best_distance:
			continue
		if not navigator.grid_of(token).may_be_reachable(token.cell, food.cell, token.physical_radius_pixels):
			continue
		best = food
		best_distance = distance
	return best


func _seek_food(token: CreatureToken, food: FoodObject) -> void:
	var food_id := food.get_instance_id()
	var distance := token.global_position.distance_to(food.global_position)
	var has_route := not token.waypoints.is_empty() or navigator.has_route_request(token)
	if distance <= token.physical_radius_pixels + FOOD_EAT_REACH or (
		token.food_target_id == food_id
		and not has_route
		and distance <= token.physical_radius_pixels + FOOD_ARRIVAL_REACH
	):
		_eat_food(token, food)
		return
	token.movement_speed = token.stats.walk_speed
	if token.food_target_id == food_id and has_route:
		return
	token.food_target_id = food_id
	token.waypoints.clear()
	navigator.cancel_route_request(token)
	navigator.request_route(
		token,
		food.cell,
		food.global_position,
		func(route: Array[Vector2]) -> void:
			token.waypoints = route
			if route.is_empty():
				token.food_retry_remaining = FOOD_RETRY_SECONDS
				token.food_target_id = 0
	)


func _eat_food(token: CreatureToken, food: FoodObject) -> void:
	token.hunger = maxf(0.0, token.hunger - food.definition.nutrition)
	token.food_target_id = 0
	token.waypoints.clear()
	navigator.cancel_route_request(token)
	food_objects.erase(food)
	food.queue_free()
	if token == selected_creature:
		status_text = "%s eats a %s." % [_creature_label(token), String(food.definition.id)]


# --- Lairs ---


func _rest_in_lair(token: CreatureToken) -> void:
	token.rest_active = true
	if token.is_sleeping:
		return
	if token.lair == null or not is_instance_valid(token.lair) or not token.lair.is_free_for(token):
		token.lair = null
		_choose_lair(token)
		if token.lair == null and token.lair_build_cell == NO_CELL:
			token.rest_active = false
			token.lair_retry_remaining = LAIR_RETRY_SECONDS
			_begin_behaviour(token, CreatureBrain.Action.IDLE)
			if token == selected_creature:
				status_text = "%s cannot find or make a lair." % _creature_label(token)
			return
	var target_cell: Vector2i = token.lair.cell if token.lair != null else token.lair_build_cell
	var target_position: Vector2 = (
		token.lair.global_position if token.lair != null else grid.cell_to_screen(target_cell)
	)
	if token.global_position.distance_to(target_position) <= LAIR_REACH:
		_settle_in_lair(token, target_cell, target_position)
		return
	token.movement_speed = token.stats.walk_speed
	if not token.waypoints.is_empty() or navigator.has_route_request(token):
		return
	navigator.request_route(
		token,
		target_cell,
		target_position,
		func(route: Array[Vector2]) -> void:
			token.waypoints = route
			if route.is_empty() and token.global_position.distance_to(target_position) > LAIR_REACH:
				_abandon_lair(token)
	)


# Claims the nearest free lair of the creature's type within reach, else picks a corner to build one.
func _choose_lair(token: CreatureToken) -> void:
	var best: LairObject
	var best_distance := INF
	var radius := float(token.stats.lair_search_radius_cells) * TILE_WIDTH
	for lair in lair_objects:
		if lair.definition.lair_type != token.stats.lair_type or not lair.is_free_for(token):
			continue
		var distance := token.global_position.distance_to(lair.global_position)
		if distance <= radius and distance < best_distance:
			best = lair
			best_distance = distance
	if best != null:
		best.occupant = token
		token.lair = best
		token.lair_build_cell = NO_CELL
		return
	token.lair_build_cell = _find_lair_site(token)


func _lair_definition_for(lair_type: StringName) -> LairDefinition:
	for definition: Variant in ELEMENT_CATALOG.objects:
		var lair_definition: LairDefinition = definition as LairDefinition
		if lair_definition != null and lair_definition.lair_type == lair_type:
			return lair_definition
	return null


func _lair_count(lair_type: StringName) -> int:
	var count := 0
	for lair in lair_objects:
		if lair.definition.lair_type == lair_type:
			count += 1
	return count


# The most enclosed open cell in reach (most walled neighbours, nearest among equals); NO_CELL when the type is at its cap or no site is free.
func _find_lair_site(token: CreatureToken) -> Vector2i:
	var definition := _lair_definition_for(token.stats.lair_type)
	if definition == null or _lair_count(definition.lair_type) >= definition.max_count:
		return NO_CELL
	var radius := token.stats.lair_search_radius_cells
	var best := NO_CELL
	var best_score := -INF
	for x_offset in range(-radius, radius + 1):
		for y_offset in range(-radius, radius + 1):
			var candidate: Vector2i = token.cell + Vector2i(x_offset, y_offset)
			if not _is_lair_site(candidate):
				continue
			var walls := _wall_neighbours(candidate)
			var distance := Vector2(x_offset, y_offset).length()
			# Each extra wall outweighs any difference in distance within the search radius.
			var score := walls * LAIR_WALL_WEIGHT - distance
			if score > best_score:
				best_score = score
				best = candidate
	return best


func _is_lair_site(cell: Vector2i) -> bool:
	if (
		not grid.inside_map(cell)
		or cells.get(cell, "void") != "open"
		or not grid.is_walkable(cell)
		or _object_blocks_movement(cell)
	):
		return false
	for lair in lair_objects:
		if maxi(absi(lair.cell.x - cell.x), absi(lair.cell.y - cell.y)) < LAIR_MIN_SPACING_CELLS:
			return false
	for token in creature_tokens:
		if token.lair_build_cell == cell:
			return false
	return true


func _wall_neighbours(cell: Vector2i) -> int:
	var walls := 0
	for x_offset in range(-1, 2):
		for y_offset in range(-1, 2):
			if x_offset == 0 and y_offset == 0:
				continue
			var terrain: String = cells.get(cell + Vector2i(x_offset, y_offset), "void")
			if terrain != "open" and terrain != "water":
				walls += 1
	return walls


func _settle_in_lair(token: CreatureToken, cell: Vector2i, position: Vector2) -> void:
	if token.lair == null:
		var definition := _lair_definition_for(token.stats.lair_type)
		if definition == null or _lair_count(definition.lair_type) >= definition.max_count:
			_abandon_lair(token)
			return
		token.lair = _spawn_lair(definition, position)
		token.lair.occupant = token
	token.lair_build_cell = NO_CELL
	token.waypoints.clear()
	navigator.cancel_route_request(token)
	token.is_sleeping = true
	token.refresh_need_icon()
	if token == selected_creature:
		status_text = "%s goes to sleep." % _creature_label(token)


func _abandon_lair(token: CreatureToken) -> void:
	if token.lair != null and is_instance_valid(token.lair) and token.lair.occupant == token:
		token.lair.occupant = null
	token.lair = null
	token.lair_build_cell = NO_CELL
	token.rest_active = false
	token.lair_retry_remaining = LAIR_RETRY_SECONDS
	_begin_behaviour(token, CreatureBrain.Action.IDLE)


func _end_rest(token: CreatureToken) -> void:
	if not token.rest_active and not token.is_sleeping and token.lair == null:
		return
	if token.lair != null and is_instance_valid(token.lair) and token.lair.occupant == token:
		token.lair.occupant = null
	token.lair = null
	token.lair_build_cell = NO_CELL
	var was_travelling := token.rest_active and not token.is_sleeping
	token.rest_active = false
	token.is_sleeping = false
	token.refresh_need_icon()
	if was_travelling:
		token.waypoints.clear()
		navigator.cancel_route_request(token)


func _spawn_lair(definition: LairDefinition, world_position: Vector2) -> LairObject:
	var lair := definition.scene.instantiate() as LairObject
	if lair == null:
		push_error("Lair scene for %s does not use LairObject." % definition.id)
		return null
	lair.definition = definition
	$Level/Decorations.add_child(lair)
	lair.global_position = world_position
	lair.cell = grid.screen_to_cell(world_position)
	lair.visible = visible_cells.has(lair.cell)
	lair_objects.append(lair)
	return lair


func _process_lairs(time_step: float) -> void:
	for lair in lair_objects.duplicate():
		if not lair.is_free_for(null):
			lair.vacant_seconds = 0.0
			continue
		lair.occupant = null
		lair.vacant_seconds += time_step
		if lair.vacant_seconds >= lair.definition.fade_seconds:
			lair_objects.erase(lair)
			lair.queue_free()


func _detect_enemies(token: CreatureToken) -> Array[CreatureToken]:
	var enemies: Array[CreatureToken] = []
	# Cells are at most one tile width apart on screen, so this bounds the vision radius.
	var detection_reach := float(token.definition.vision_radius + 1) * grid.TILE_WIDTH
	for candidate in navigator.creatures_near(token.global_position, detection_reach):
		if (
			candidate == token
			or candidate.is_dead
			or candidate.is_exiting_gate
			or candidate.definition.faction == token.definition.faction
		):
			continue
		if _can_detect_creature(token, candidate):
			enemies.append(candidate)
	return enemies


func _can_detect_creature(observer: CreatureToken, candidate: CreatureToken) -> bool:
	var cell_offset: Vector2i = candidate.cell - observer.cell
	var vision_radius: int = observer.definition.vision_radius
	if cell_offset.length_squared() > vision_radius * vision_radius:
		return false
	return _has_line_of_sight(observer.cell, candidate.cell)


func _all_live_creatures() -> Array[CreatureToken]:
	var result: Array[CreatureToken] = []
	if mole_spawned and not mole_token.is_dead:
		result.append(mole_token)
	for token in creature_tokens:
		if not token.is_dead:
			result.append(token)
	return result


func _advance_death_animations(time_step: float) -> void:
	if mole_token.death_animation_active:
		mole_token.advance_death_animation(time_step)
	for token in creature_tokens:
		if token.death_animation_active:
			token.advance_death_animation(time_step)


func _perform_attack(attacker: CreatureToken, target: CreatureToken) -> void:
	if attacker.definition.faction == target.definition.faction:
		push_error("Blocked friendly fire: %s attempted to attack %s." % [_creature_label(attacker), _creature_label(target)])
		return
	var attack := attacker.definition.attack
	if attack == null:
		return
	var damage := maxf(0.0, attacker.stats.attack_damage - target.stats.defence)
	attacker.attack_cooldown_remaining = attack.cooldown_seconds
	if visible_cells.has(target.cell):
		_spawn_combat_effect(target.global_position, false, target.global_position - attacker.global_position)
		if damage > 0.0:
			_spawn_combat_effect(target.global_position, true, attacker.global_position - target.global_position)
	if target == mole_token and manual_move_active:
		manual_move_active = false
		mole_token.waypoints.clear()
	elif target.manual_order_active:
		target.manual_order_active = false
		target.waypoints.clear()
	var defeated := target.receive_damage(damage)
	var attacker_name := _creature_label(attacker)
	var target_name := _creature_label(target)
	if damage <= 0.0:
		status_text = "%s's dagger glances off %s's defence." % [attacker_name, target_name]
	else:
		status_text = "%s hits %s for %.0f damage." % [attacker_name, target_name, damage]
	if defeated:
		_handle_defeat(target, status_text + " %s is defeated." % target_name, "The Magic Mole has been defeated.")


# Shared clean-up after a creature dies, whatever killed it.
func _handle_defeat(target: CreatureToken, message: String, mole_message: String) -> void:
	status_text = message
	_end_rest(target)
	navigator.cancel_route_request(target)
	target.waypoints.clear()
	if tracked_creature == target:
		tracked_creature = null
	if selected_creature == target:
		selected_creature = null
	if target == mole_token:
		mole_present = false
		status_text = mole_message
	if _living_denizen_count() == 0:
		game_outcome = "The Adventurers win."
		status_text = "All Denizens have been defeated."
	_update_vision()


# A creature whose food or energy runs out dies.
func _exertion_of(token: CreatureToken) -> float:
	var exertion := 1.0
	if token == mole_token and active_dig_cell != NO_CELL:
		exertion = token.stats.dig_exertion
	if token.behaviour_action in [CreatureBrain.Action.ATTACK, CreatureBrain.Action.CHASE, CreatureBrain.Action.FLEE]:
		exertion = maxf(exertion, token.stats.fight_exertion)
	return exertion


func _check_needs_deaths() -> void:
	for token in _all_live_creatures():
		var cause := ""
		if token.hunger >= 1.0:
			cause = "starved"
		elif token.fatigue >= 1.0:
			cause = "collapsed from exhaustion"
		if cause == "" or not token.receive_damage(token.current_health):
			continue
		var label := _creature_label(token)
		_handle_defeat(token, "%s %s." % [label, cause], "The Magic Mole %s." % cause)


func _spawn_combat_effect(effect_position: Vector2, is_damage: bool, direction: Vector2) -> void:
	var effect := COMBAT_EFFECT_SCENE.instantiate() as CombatEffect
	if effect == null:
		return
	effect.configure(is_damage, direction)
	add_child(effect)
	effect.global_position = effect_position


func _living_denizen_count() -> int:
	var count := 0
	for token in _all_live_creatures():
		if token.definition.faction == &"denizen":
			count += 1
	return count


func _creature_label(token: CreatureToken) -> String:
	match token.definition.id:
		&"magic_mole":
			return "Magic Mole"
		&"goblin":
			return "Goblin"
		&"halfling":
			return "Halfling"
	return String(token.definition.id).capitalize()


func _approach_cell(token: CreatureToken, target: CreatureToken) -> Vector2i:
	for offset in NavigationGrid.PATH_DIRECTIONS:
		var current_cell: Vector2i = target.cell + offset
		if current_cell == token.cell and navigator.grid_of(token).can_traverse(target.cell, current_cell):
			return current_cell

	var best_cell := NO_CELL
	var best_distance := INF
	for offset in NavigationGrid.PATH_DIRECTIONS:
		var candidate: Vector2i = target.cell + offset
		if not navigator.grid_of(token).can_traverse(target.cell, candidate):
			continue
		var distance := token.global_position.distance_squared_to(grid.cell_to_screen(candidate))
		if (
			distance < best_distance
			and navigator.grid_of(token).may_be_reachable(token.cell, candidate, token.physical_radius_pixels)
		):
			best_distance = distance
			best_cell = candidate
	return best_cell


func _combat_approach_position(
	token: CreatureToken, target: CreatureToken, cell: Vector2i
) -> Vector2:
	var center := grid.cell_to_screen(cell)
	var best_position := Vector2.INF
	var best_distance := INF
	for candidate in _position_candidates_in_cell(cell, center):
		if (
			grid.screen_to_cell(candidate) != cell
			or not navigator.has_room_for_creature(token, candidate)
			or not navigator.grid_of(token).has_terrain_clearance(candidate, token.physical_radius_pixels)
		):
			continue
		var distance := candidate.distance_squared_to(target.global_position)
		if distance < best_distance:
			best_distance = distance
			best_position = candidate
	return best_position


func _sync_creature_layer() -> void:
	var mole_visible := mole_present and not mole_token.is_dead
	if mole_token.death_animation_active:
		mole_visible = true
	mole_token.set_state(
		mole_token.global_position, mole_visible, selected_creature == mole_token and not mole_token.is_dead
	)
	for food in food_objects:
		food.visible = visible_cells.has(food.cell)
	for lair in lair_objects:
		lair.visible = visible_cells.has(lair.cell)
	for token in creature_tokens:
		if token.is_dead:
			if token.death_animation_active:
				token.set_state(token.global_position, true, false)
			else:
				token.hide()
			continue
		var token_visible := visible_cells.has(token.cell)
		if token.is_exiting_gate and not token.waypoints.is_empty():
			token_visible = visible_cells.has(grid.screen_to_cell(token.waypoints[-1]))
		token.set_state(token.global_position, token_visible, selected_creature == token)


func _find_adjacent_open_cell(
	gate_cell: Vector2i,
	token: CreatureToken,
	preferred_cell: Vector2i,
	exit_route_out: Array[Vector2]
) -> Vector2i:
	# Orthogonal exits come first; diagonals are used only when the four sides are blocked.
	var candidate_cells: Array[Vector2i] = []
	var preferred_delta := preferred_cell - gate_cell
	if (
		preferred_cell != NO_CELL
		and maxi(absi(preferred_delta.x), absi(preferred_delta.y)) == 1
	):
		candidate_cells.append(preferred_cell)
	for offset in NavigationGrid.PATH_DIRECTIONS:
		var candidate: Vector2i = gate_cell + offset
		if not candidate_cells.has(candidate):
			candidate_cells.append(candidate)
	for candidate in candidate_cells:
		if _object_blocks_movement(candidate):
			continue
		if grid.can_traverse(gate_cell, candidate):
			for position in _position_candidates_in_cell(candidate, grid.cell_to_screen(candidate)):
				if (
					grid.screen_to_cell(position) != candidate
					or not navigator.has_room_for_creature(token, position)
					or not grid.has_terrain_clearance(position, token.physical_radius_pixels)
				):
					continue
				var candidate_route := _gate_exit_route(
					gate_cell, position, token.physical_radius_pixels
				)
				if candidate_route.is_empty():
					continue
				exit_route_out.append_array(candidate_route)
				return candidate
	return NO_CELL


func _gate_exit_route(
	gate_cell: Vector2i, destination: Vector2, physical_radius: float
) -> Array[Vector2]:
	var empty_route: Array[Vector2] = []
	var start_position := grid.cell_to_screen(gate_cell)
	var direct_route: Array[Vector2] = [destination]
	if grid.waypoints_are_traversable(start_position, direct_route, physical_radius):
		return direct_route
	return empty_route


func _update_vision() -> void:
	visible_cells.clear()
	vision_sources.clear()
	for cell in gate_objects:
		var gate := gate_objects[cell] as GateObject
		if gate.definition != null and gate.definition.provides_vision:
			_reveal_vision_from(cell, gate.definition.vision_radius)
	if mole_present:
		_reveal_vision_from(mole_token.cell, mole_definition.vision_radius)
	for token in creature_tokens:
		if not token.is_dead and token.definition.faction == &"denizen":
			_reveal_vision_from(token.cell, token.definition.vision_radius)
	for cell in visible_cells:
		explored_cells[cell] = true
		remembered_cells[cell] = cells.get(cell, "rock")
	for cell in gate_objects:
		var gate := gate_objects[cell] as GateObject
		gate.set_explored_state(explored_cells.has(cell), visible_cells.has(cell))


func _reveal_vision_from(source: Vector2i, radius: int = VISION_RADIUS) -> void:
	var seen: Array[Vector2i] = []
	var seen_open := {source: true}
	for y_offset in range(-radius, radius + 1):
		for x_offset in range(-radius, radius + 1):
			if x_offset * x_offset + y_offset * y_offset > radius * radius:
				continue
			var target := source + Vector2i(x_offset, y_offset)
			if cells.get(target, "void") == "void":
				continue
			if not _has_line_of_sight(source, target):
				continue
			seen.append(target)
			if not _terrain_blocks_vision(target):
				seen_open[target] = true
	for target in seen:
		# A solid tile is only seen if some open tile beside it is seen; this hides
		# rock that is merely touching a corner of the view.
		if seen_open.has(target) or _is_face_visible(target, seen_open):
			visible_cells[target] = true
			var sources: Array = vision_sources.get(target, [])
			sources.append(Vector3(source.x, source.y, radius))
			vision_sources[target] = sources


func _is_face_visible(target: Vector2i, seen_open: Dictionary) -> bool:
	for offset in [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]:
		if seen_open.has(target + offset):
			return true
	return false


# A ray is blocked by solid tiles in its path, or when it squeezes diagonally
# between two solid tiles. Passing a single solid corner is allowed.
func _has_line_of_sight(source: Vector2i, target: Vector2i) -> bool:
	var ray := grid.grid_line(source, target)
	for index in range(1, ray.size()):
		var previous := ray[index - 1]
		var current := ray[index]
		var step := current - previous
		if step.x != 0 and step.y != 0:
			var side_x := previous + Vector2i(step.x, 0)
			var side_y := previous + Vector2i(0, step.y)
			if _terrain_blocks_vision(side_x) and _terrain_blocks_vision(side_y):
				return false
		# Rock itself is visible, but it blocks vision beyond its face.
		if index < ray.size() - 1 and _terrain_blocks_vision(current):
			return false
	return true


func _terrain_blocks_vision(cell: Vector2i) -> bool:
	var tile_type: String = cells.get(cell, "void")
	var definition := _terrain_definition(tile_type)
	return tile_type == "void" or definition == null or definition.blocks_vision


func _is_idle(token: CreatureToken) -> bool:
	if not token.waypoints.is_empty() or token.is_exiting_gate or token.manual_order_active:
		return false
	if token == mole_token:
		return (
			active_dig_cell == NO_CELL
			and not manual_move_active
			and not manual_route_pending
			and not dig_assignment_pending
			and not move_into_dug_cell
		)
	return true


func _on_route_abandoned(token: CreatureToken) -> void:
	if token == selected_creature:
		status_text = "%s cannot find a way past." % _creature_label(token)


func _on_make_way_requested(blocker: CreatureToken, position: Vector2) -> void:
	blocker.waypoints = [position]
	if blocker == mole_token:
		manual_move_active = true
	else:
		blocker.manual_order_active = true
