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
var visible_cells: Dictionary = {}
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
	navigator.creatures_source = _all_live_creatures
	brain.grid = grid
	brain.navigator = navigator
	brain.detect_enemies = _detect_enemies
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
	mole_token.initialize(mole_definition, mole_start_cell, PIXELS_PER_METER)
	resource_cells[grid.map_origin + Vector2i(6, 5)] = "Glow crystal"
	mole_token.global_position = grid.cell_to_screen(mole_start_cell)
	_sync_creature_layer()
	status_text = "A Magic Mole will arrive from the Denizen Gate in about five seconds."
	_update_vision()
	queue_redraw()


func _process(delta: float) -> void:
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
	navigator.advance_along_waypoints(
		mole_token,
		mole_token.waypoints,
		delta * speed_options[speed_index],
		mole_token.stats.walk_speed
	)

	var cell_under_mole := grid.screen_to_cell(mole_token.global_position)
	if grid.inside_map(cell_under_mole) and grid.is_walkable(cell_under_mole) and cell_under_mole != mole_token.cell:
		mole_token.cell = cell_under_mole
		vision_dirty = true

	var digging_at_face := active_dig_cell != NO_CELL and mole_token.waypoints.is_empty()
	var direction_to_rock := (
		grid.cell_to_screen(active_dig_cell) - mole_token.global_position
		if active_dig_cell != NO_CELL
		else Vector2.DOWN
	)
	mole_token.set_dig_animation(
		digging_at_face, direction_to_rock, delta * speed_options[speed_index]
	)
	if mole_token.waypoints.is_empty():
		if not mole_token.is_exiting_gate:
			mole_token.gate_exit_start_cell = NO_CELL
		if mole_token.is_exiting_gate:
			mole_token.is_exiting_gate = false
			mole_token.gate_exit_start_cell = NO_CELL
			status_text = "The Magic Mole has moved clear of the Denizen Gate. Click it to select it."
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
	var fill_color: Color

	if tile_type == "adamant":
		fill_color = Color("3d4763")
	elif is_open:
		fill_color = Color("55483b") if (cell.x + cell.y) % 2 == 0 else Color("5e4e3e")
	else:
		fill_color = Color("788276") if (cell.x * 3 + cell.y) % 3 == 0 else Color("68766c")
		# Give the rock a shallow front face so the map reads as a carved volume.
		var left_face := Color("414b46")
		var right_face := Color("343e3b")
		if not is_visible:
			left_face = left_face.darkened(0.62)
			right_face = right_face.darkened(0.62)
		draw_colored_polygon(
			PackedVector2Array([left, bottom, bottom + Vector2(0, 7), left + Vector2(0, 7)]),
			left_face
		)
		draw_colored_polygon(
			PackedVector2Array([right, bottom, bottom + Vector2(0, 7), right + Vector2(0, 7)]),
			right_face
		)

	if not is_visible:
		fill_color = fill_color.darkened(0.62)

	draw_colored_polygon(diamond, fill_color)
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


func _draw_button(rect: Rect2, label: String, active: bool) -> void:
	var fill := Color("795f43") if active else Color("29363b")
	draw_rect(rect, fill)
	draw_rect(rect, Color("84938a"), false, 1.0)
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(10, 21), label, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 16, 13, Color("f2e8d5"))


func _input(event: InputEvent) -> void:
	if event is InputEventKey:
		if event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
			if selected_creature != null:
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
	elif not _is_walkable_type(tile_type):
		status_text = "%s cannot be dug." % tile_type.capitalize()
	elif selected_creature == mole_token:
		_move_mole_to(cell, world_click)
	else:
		_move_combat_creature_to(selected_creature, cell, world_click)
	queue_redraw()


func _select_creature(token: CreatureToken) -> void:
	selected_creature = token
	tracked_creature = token if token.definition.faction == &"denizen" else null
	status_text = "%s selected. Click open ground to move it." % _creature_label(token)


func _deselect_creature() -> void:
	var previous := selected_creature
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
			and grid.has_terrain_clearance(candidate, token.physical_radius_pixels)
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
	if not grid.is_walkable(cell):
		return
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
			if not grid.is_walkable(approach):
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
			and grid.has_terrain_clearance(candidate, mole_token.physical_radius_pixels)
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
		if token.is_dead or not token.visible:
			continue
		token.attack_cooldown_remaining = maxf(0.0, token.attack_cooldown_remaining - time_step)
		if token.is_exiting_gate:
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			if token.waypoints.is_empty():
				token.is_exiting_gate = false
				token.gate_exit_start_cell = NO_CELL
			continue
		if token.manual_order_active:
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			continue
		var decision := brain.decide(token, time_step)
		match decision.action:
			CreatureBrain.Action.ATTACK:
				_begin_behaviour(token, decision.action)
				token.combat_target_id = decision.target.get_instance_id()
				token.combat_target_cell = decision.target.cell
				token.waypoints.clear()
				navigator.cancel_route_request(token)
				if token.attack_cooldown_remaining <= 0.0:
					_perform_attack(token, decision.target)
			CreatureBrain.Action.CHASE:
				_begin_behaviour(token, decision.action)
				_chase_target(token, decision.target)
			CreatureBrain.Action.FLEE:
				_begin_behaviour(token, decision.action)
				if decision.destination != NO_CELL:
					_start_route_to_cell(token, decision.destination, token.stats.run_speed)
			CreatureBrain.Action.IDLE:
				# A chase or flight ends when nothing is left to chase or flee from.
				if token.behaviour_action in [CreatureBrain.Action.CHASE, CreatureBrain.Action.FLEE, CreatureBrain.Action.ATTACK]:
					token.waypoints.clear()
					navigator.cancel_route_request(token)
					token.combat_target_id = 0
					token.combat_target_cell = NO_CELL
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


func _advance_creature(token: CreatureToken, delta: float) -> void:
	navigator.advance_along_waypoints(token, token.waypoints, delta, token.movement_speed)
	var new_cell := grid.screen_to_cell(token.global_position)
	if new_cell != token.cell and grid.is_walkable(new_cell):
		token.cell = new_cell
		vision_dirty = true
	if token.manual_order_active and token.waypoints.is_empty():
		token.manual_order_active = false
		if token == selected_creature:
			status_text = "%s reached the selected position." % _creature_label(token)


func _detect_enemies(token: CreatureToken) -> Array[CreatureToken]:
	var enemies: Array[CreatureToken] = []
	# Cells are at most one tile width apart on screen, so this bounds the vision radius.
	var detection_reach := float(token.definition.vision_radius + 1) * grid.TILE_WIDTH
	for candidate in navigator.creatures_near(token.global_position, detection_reach):
		if (
			candidate == token
			or candidate.is_dead
			or candidate.is_exiting_gate
			or not candidate.visible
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
		target.waypoints.clear()
		if tracked_creature == target:
			tracked_creature = null
		if selected_creature == target:
			selected_creature = null
		if target == mole_token:
			mole_present = false
			if selected_creature == mole_token:
				selected_creature = null
			mole_token.waypoints.clear()
			status_text = "The Magic Mole has been defeated."
		else:
			status_text += " %s is defeated." % target_name
		if _living_denizen_count() == 0:
			game_outcome = "The Adventurers win."
			status_text = "All Denizens have been defeated."
		_update_vision()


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
		if current_cell == token.cell and grid.can_traverse(target.cell, current_cell):
			return current_cell

	var best_cell := NO_CELL
	var best_distance := INF
	for offset in NavigationGrid.PATH_DIRECTIONS:
		var candidate: Vector2i = target.cell + offset
		if not grid.can_traverse(target.cell, candidate):
			continue
		var distance := token.global_position.distance_squared_to(grid.cell_to_screen(candidate))
		if (
			distance < best_distance
			and grid.may_be_reachable(token.cell, candidate, token.physical_radius_pixels)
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
			or not grid.has_terrain_clearance(candidate, token.physical_radius_pixels)
		):
			continue
		var distance := candidate.distance_squared_to(target.global_position)
		if distance < best_distance:
			best_distance = distance
			best_position = candidate
	return best_position


func _sync_creature_layer() -> void:
	mole_token.set_state(mole_token.global_position, mole_present and not mole_token.is_dead, selected_creature == mole_token and not mole_token.is_dead)
	for token in creature_tokens:
		if token.is_dead:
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
	for y_offset in range(-radius, radius + 1):
		for x_offset in range(-radius, radius + 1):
			if x_offset * x_offset + y_offset * y_offset > radius * radius:
				continue
			var target := source + Vector2i(x_offset, y_offset)
			if cells.get(target, "void") == "void":
				continue
			if not _has_line_of_sight(source, target):
				continue
			visible_cells[target] = true


func _has_line_of_sight(source: Vector2i, target: Vector2i) -> bool:
	var ray := grid.grid_line(source, target)
	# Rock is visible at the edge of sight but blocks vision beyond itself.
	for index in range(1, ray.size() - 1):
		var tile_type: String = cells.get(ray[index], "rock")
		var definition := _terrain_definition(tile_type)
		if tile_type == "void" or definition == null or definition.blocks_vision:
			return false
	return true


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
