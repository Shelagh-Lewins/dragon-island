extends Node2D

const TILE_WIDTH := 72.0
const TILE_HEIGHT := 36.0
const TILE_WIDTH_METERS := 2.0
const PIXELS_PER_METER := TILE_WIDTH / TILE_WIDTH_METERS
const MIN_ZOOM := 0.75
const MAX_ZOOM := 3.0
const DEFAULT_ZOOM := 2.0
const ZOOM_FACTOR := 1.2
const PAN_DRAG_THRESHOLD := 6.0
const TRACKING_MARGIN_X := 80.0
const TRACKING_TOP := 150.0
const TRACKING_BOTTOM_MARGIN := 70.0
const MIN_TRACKING_PAN_SPEED := 900.0
const MIN_CREATURE_CLICK_RADIUS := 14.0
const CREATURE_CLICK_PADDING := 12.0
const CREATURE_SEPARATION_GAP := 2.0
const CREATURE_AVOIDANCE_MARGIN := 3.0
const CREATURE_AVOIDANCE_HORIZON := 0.75
const CREATURE_PRIORITY_TIE_THRESHOLD := 4.0
const MAX_MOVEMENT_STEP := 4.0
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
const NO_CELL := Vector2i(-1, -1)
const DIG_APPROACH_DIRECTIONS := [Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN]
const ELEMENT_CATALOG: LevelElementCatalog = preload("res://resources/level_element_catalog.tres")
const COMBAT_EFFECT_SCENE: PackedScene = preload("res://scenes/creatures/combat_effect.tscn")
const PATH_DIRECTIONS := [
	Vector2i.LEFT, Vector2i.RIGHT, Vector2i.UP, Vector2i.DOWN,
	Vector2i(-1, -1), Vector2i(1, -1), Vector2i(-1, 1), Vector2i(1, 1),
]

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
var explored_cells: Dictionary = {}
var remembered_cells: Dictionary = {}
var map_origin := Vector2i.ZERO
var map_width := 0
var map_height := 0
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
var move_into_dug_cell := false
var manual_move_active := false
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
var left_press_is_double_click := false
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
	map_origin = used_rect.position
	map_width = used_rect.size.x
	map_height = used_rect.size.y
	for y in range(map_height):
		for x in range(map_width):
			cells[map_origin + Vector2i(x, y)] = "void"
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
		gate.set_runtime_position(_cell_to_screen(gate_cell))
		if not found_denizen_gate and gate.definition != null and gate.definition.faction == &"denizen":
			mole_start_cell = gate_cell
			found_denizen_gate = true
	mole_token.initialize(mole_definition, mole_start_cell, PIXELS_PER_METER)
	resource_cells[map_origin + Vector2i(6, 5)] = "Glow crystal"
	mole_token.global_position = _cell_to_screen(mole_start_cell)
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

	_process_mole(delta)
	_process_combat_creatures(delta)

	_update_camera_tracking(delta)
	_sync_creature_layer()
	queue_redraw()


func _process_mole(delta: float) -> void:
	if not mole_present or mole_token.is_dead:
		mole_token.is_moving = false
		return
	_advance_along_waypoints(
		mole_token,
		mole_token.waypoints,
		delta * speed_options[speed_index],
		mole_token.stats.walk_speed
	)

	var cell_under_mole := _screen_to_cell(mole_token.global_position)
	if _inside_map(cell_under_mole) and _is_walkable(cell_under_mole) and cell_under_mole != mole_token.cell:
		mole_token.cell = cell_under_mole
		_update_vision()

	if mole_token.waypoints.is_empty():
		if mole_token.is_exiting_gate:
			mole_token.is_exiting_gate = false
			status_text = "The Magic Mole has moved clear of the Denizen Gate. Click it to select it."
		elif active_dig_cell != NO_CELL:
			dig_progress += delta * speed_options[speed_index]
			if dig_progress >= mole_definition.dig_seconds:
				_complete_dig()
		elif move_into_dug_cell:
			move_into_dug_cell = false
			_assign_next_dig()
		elif manual_move_active:
			manual_move_active = false
			status_text = "The Magic Mole reached the selected position."
			if not dig_orders.is_empty():
				_assign_next_dig()
		elif not dig_orders.is_empty():
			_assign_next_dig()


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
	for diagonal in range(map_width + map_height - 1):
		for x in range(map_width):
			var y := diagonal - x
			if y < 0 or y >= map_height:
				continue
			var cell := map_origin + Vector2i(x, y)
			_draw_cell(cell)


func _draw_cell(cell: Vector2i) -> void:
	if cells.get(cell, "void") == "void":
		return
	if not explored_cells.has(cell):
		return

	var center := _cell_to_screen(cell)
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


func _is_walkable(cell: Vector2i) -> bool:
	if _object_blocks_movement(cell):
		return false
	var tile_type: String = cells.get(cell, "rock")
	return _is_walkable_type(tile_type)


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
		"Zoom %d%% | Pan: drag | Double-click to track"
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
	if event is InputEventMouseMotion:
		if left_press_pending:
			if (
				not left_press_was_dragged
				and event.position.distance_to(left_press_start_position) >= PAN_DRAG_THRESHOLD
			):
				left_press_was_dragged = true
				if left_press_can_pan:
					_stop_camera_tracking()
					view_offset += event.position - left_press_start_position
					_update_canvas_transform()
			elif left_press_was_dragged and left_press_can_pan:
				_stop_camera_tracking()
				view_offset += event.relative
				_update_canvas_transform()
		elif is_middle_panning:
			if event.relative.length_squared() > 0.0:
				_stop_camera_tracking()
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
		left_press_is_double_click = event.double_click
		left_press_start_position = event.position
		return
	if left_press_pending:
		var was_dragged := left_press_was_dragged
		var was_double_click := left_press_is_double_click
		left_press_pending = false
		left_press_was_dragged = false
		left_press_can_pan = false
		left_press_is_double_click = false
		if not was_dragged:
			_handle_left_click(event.position, was_double_click)


func _can_pan_from(screen_position: Vector2) -> bool:
	if screen_position.y < 132.0:
		return false
	if screen_position.y > get_viewport_rect().size.y - 48.0:
		return false
	return true


func _handle_left_click(click: Vector2, is_double_click: bool) -> void:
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
		_stop_camera_tracking()
		_update_canvas_transform()
		return
	if not game_outcome.is_empty():
		return
	var world_click := get_viewport().canvas_transform.affine_inverse() * click
	var clicked_creature := _creature_at_position(world_click)
	if clicked_creature != null:
		if is_double_click and clicked_creature.definition.faction == &"denizen":
			selected_creature = clicked_creature
			tracked_creature = clicked_creature
		elif selected_creature == clicked_creature:
			selected_creature = null
			tracked_creature = null
		else:
			selected_creature = clicked_creature
			tracked_creature = null
		_sync_creature_layer()
		if tracked_creature == clicked_creature:
			status_text = "%s selected and tracked. Click open ground to move it." % _creature_label(clicked_creature)
		elif selected_creature != null:
			status_text = "%s selected. Click open ground to move it." % _creature_label(clicked_creature)
		else:
			status_text = "%s deselected." % _creature_label(clicked_creature)
		queue_redraw()
		return
	if selected_creature == null:
		status_text = "Select the Magic Mole or Goblin before giving it an order."
		queue_redraw()
		return
	if click.y > get_viewport_rect().size.y - 48:
		return

	var cell := _screen_to_cell(world_click)
	if not _inside_map(cell):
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


func _update_camera_tracking(delta: float) -> void:
	if tracked_creature == null:
		return
	if not is_instance_valid(tracked_creature) or tracked_creature.is_dead:
		tracked_creature = null
		return
	var view_size := get_viewport_rect().size
	var safe_rect := Rect2(
		Vector2(TRACKING_MARGIN_X, TRACKING_TOP),
		Vector2(
			view_size.x - TRACKING_MARGIN_X * 2.0,
			view_size.y - TRACKING_TOP - TRACKING_BOTTOM_MARGIN
		)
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


func _stop_camera_tracking() -> void:
	if tracked_creature == null:
		return
	tracked_creature = null
	if selected_creature != null:
		status_text = "%s selected. Camera tracking stopped." % _creature_label(selected_creature)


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
	if token.global_position.distance_to(target_position) < 1.0:
		status_text = "%s is already there." % _creature_label(token)
		return
	if token.cell == destination:
		token.waypoints = [target_position]
	else:
		var route := _find_path(token.cell, destination)
		if route.is_empty():
			status_text = "That tile is not reachable by %s." % _creature_label(token)
			return
		token.waypoints = _smooth_route_from(token.global_position, route)
		token.waypoints[-1] = target_position
	token.manual_order_active = true
	status_text = "%s is moving to the selected position." % _creature_label(token)


func _available_position_in_cell(
	token: CreatureToken, cell: Vector2i, preferred_position: Vector2
) -> Vector2:
	for candidate in _position_candidates_in_cell(cell, preferred_position):
		if _screen_to_cell(candidate) != cell:
			continue
		if _has_room_for_creature(token, cell, candidate):
			return candidate
	return preferred_position


func _position_candidates_in_cell(cell: Vector2i, preferred_position: Vector2) -> Array[Vector2]:
	var center := _cell_to_screen(cell)
	var candidates: Array[Vector2] = [preferred_position]
	for offset in CREATURE_CELL_OFFSETS:
		var candidate := center + offset
		if not candidates.has(candidate):
			candidates.append(candidate)
	return candidates


func _has_room_for_creature(token: CreatureToken, cell: Vector2i, candidate: Vector2) -> bool:
	for other in _all_live_creatures():
		if other == token or not other.visible:
			continue
		var positions: Array[Vector2] = []
		if other.cell == cell or _screen_to_cell(other.global_position) == cell:
			positions.append(other.global_position)
		if not other.waypoints.is_empty():
			var other_destination: Vector2 = other.waypoints[-1]
			if _screen_to_cell(other_destination) == cell:
				positions.append(other_destination)
		if positions.is_empty():
			continue
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		for other_position in positions:
			if candidate.distance_to(other_position) < minimum_distance:
				return false
	return true


func _toggle_dig_order(cell: Vector2i) -> void:
	if dig_orders.has(cell):
		dig_orders.erase(cell)
		if active_dig_cell == cell:
			active_dig_cell = NO_CELL
			dig_progress = 0.0
			mole_token.waypoints.clear()
			_assign_next_dig()
		status_text = "Dig order removed."
		return

	dig_orders.append(cell)
	status_text = "Dig order placed. The Magic Mole will work only on selected rock."
	if active_dig_cell == NO_CELL and not manual_move_active and not move_into_dug_cell:
		_assign_next_dig()


func _move_mole_to(cell: Vector2i, destination_position: Vector2) -> void:
	if not _is_walkable(cell):
		return
	dig_orders.clear()
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	move_into_dug_cell = false
	var target_position := _available_position_in_cell(mole_token, cell, destination_position)
	if mole_token.global_position.distance_to(target_position) < 1.0:
		manual_move_active = false
		mole_token.waypoints.clear()
		status_text = "The Magic Mole is already there."
		return
	if cell == mole_token.cell:
		mole_token.waypoints = [target_position]
	else:
		mole_token.waypoints = _plan_mole_waypoints(
			mole_token.cell, cell, mole_token.global_position
		)
		if mole_token.waypoints.is_empty():
			mole_token.waypoints.clear()
			status_text = "No safe path is available to that tile."
			return
		mole_token.waypoints[-1] = target_position
	mole_token.is_exiting_gate = false
	manual_move_active = not mole_token.waypoints.is_empty()
	status_text = "The Magic Mole is moving."


func _plan_mole_waypoints(
	start_cell: Vector2i, destination_cell: Vector2i, start_position: Vector2
) -> Array[Vector2]:
	if start_cell == destination_cell:
		return []
	var route := _find_path(start_cell, destination_cell)
	if route.is_empty():
		return []

	var blocked_cell := NO_CELL
	for other in _all_live_creatures():
		if other == mole_token or not other.visible or other.is_moving:
			continue
		var other_cell := _screen_to_cell(other.global_position)
		if other_cell == destination_cell:
			continue
		var clearance := (
			mole_token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		if not _route_passes_near_creature(
			start_position, route, other.global_position, clearance
		):
			continue
		blocked_cell = other_cell
		route = _find_path(start_cell, destination_cell, blocked_cell)
		if route.is_empty():
			return []
		break

	return _smooth_route_from(start_position, route, blocked_cell)


func _route_passes_near_creature(
	start_position: Vector2, route: Array[Vector2i], creature_position: Vector2, clearance: float
) -> bool:
	var previous_position := start_position
	for cell in route:
		var next_position := _cell_to_screen(cell)
		var segment := next_position - previous_position
		var closest_t := 0.0
		if segment.length_squared() > 0.001:
			closest_t = clampf(
				(creature_position - previous_position).dot(segment) / segment.length_squared(),
				0.0,
				1.0
			)
		var closest_position := previous_position + segment * closest_t
		if closest_position.distance_to(creature_position) <= clearance:
			return true
		previous_position = next_position
	return false


func _assign_next_dig() -> void:
	if active_dig_cell != NO_CELL or dig_orders.is_empty() or manual_move_active or move_into_dug_cell:
		return

	var best_cell := NO_CELL
	var best_waypoints: Array[Vector2] = []
	var best_length := 1_000_000
	for rock_cell in dig_orders:
		if cells.get(rock_cell, "rock") != "rock":
			continue
		for offset in DIG_APPROACH_DIRECTIONS:
			var approach: Vector2i = rock_cell + offset
			if not _is_walkable(approach):
				continue
			var waypoints := _plan_mole_waypoints(
				mole_token.cell, approach, mole_token.global_position
			)
			if (waypoints.is_empty() and approach == mole_token.cell) or not waypoints.is_empty():
				if waypoints.size() < best_length:
					best_cell = rock_cell
					best_waypoints = waypoints
					best_length = waypoints.size()

	if best_cell == NO_CELL:
		status_text = "No selected rock is reachable from the Magic Mole."
		return

	active_dig_cell = best_cell
	mole_token.waypoints = best_waypoints
	dig_progress = 0.0
	status_text = "The Magic Mole is heading to the selected rock."


func _complete_dig() -> void:
	var dug_cell := active_dig_cell
	if dug_cell == NO_CELL or not dig_orders.has(dug_cell):
		active_dig_cell = NO_CELL
		dig_progress = 0.0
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
	mole_token.waypoints = [_cell_to_screen(dug_cell)]
	move_into_dug_cell = true


func _try_spawn_mole_from_gate() -> void:
	var gate_cell := mole_token.cell
	var exit_positions: Array[Vector2] = []
	var exit_cell := _find_adjacent_open_cell(
		gate_cell, mole_token, NO_CELL, exit_positions
	)
	if exit_cell == NO_CELL:
		mole_arrival_remaining = SPAWN_RETRY_SECONDS
		status_text = "The Denizen Gate needs a clear exit route for the Magic Mole to emerge."
		return

	mole_present = true
	mole_spawned = true
	mole_token.is_exiting_gate = true
	mole_token.global_position = _cell_to_screen(gate_cell)
	mole_token.waypoints = [exit_positions[0]]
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
	token.global_position = _cell_to_screen(gate_cell)
	var preferred_exit_cell := NO_CELL
	if (
		mole_present
		and not mole_token.is_dead
		and definition.faction == mole_token.definition.faction
	):
		preferred_exit_cell = mole_token.cell
	var exit_positions: Array[Vector2] = []
	var exit_cell := _find_adjacent_open_cell(
		gate_cell, token, preferred_exit_cell, exit_positions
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
	token.global_position = _cell_to_screen(gate_cell)
	token.waypoints = [exit_positions[0]]
	token.is_exiting_gate = true
	token.set_state(token.global_position, visible_cells.has(exit_cell), false)
	creature_tokens.append(token)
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
			continue
		if token.manual_order_active:
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			continue
		var target := _nearest_enemy(token)
		if target == null:
			token.waypoints.clear()
			token.combat_target_id = 0
			token.combat_target_cell = NO_CELL
			continue
		var attack := token.definition.attack
		if attack != null and _is_within_attack_range(token, target):
			token.combat_target_id = target.get_instance_id()
			token.combat_target_cell = target.cell
			token.waypoints.clear()
			if token.attack_cooldown_remaining <= 0.0:
				_perform_attack(token, target)
			continue
		var target_id := target.get_instance_id()
		if (
			token.combat_target_id != target_id
			or token.combat_target_cell != target.cell
			or token.waypoints.is_empty()
		):
			token.combat_target_id = target_id
			token.combat_target_cell = target.cell
			var destination := _approach_cell(token, target)
			if destination != NO_CELL:
				var route := _find_path(token.cell, destination)
				if route.is_empty() and destination != token.cell:
					token.waypoints.clear()
				elif destination == token.cell:
					var approach_position := _combat_approach_position(token, target, destination)
					if token.global_position.distance_to(approach_position) > 1.0:
						token.waypoints = [approach_position]
					else:
						token.waypoints.clear()
				else:
					token.waypoints = _smooth_route_from(token.global_position, route)
					token.waypoints[-1] = _available_position_in_cell(
						token, destination, _cell_to_screen(destination)
					)
			else:
				token.waypoints.clear()
		if not token.waypoints.is_empty():
			_advance_creature(token, time_step)


func _advance_creature(token: CreatureToken, delta: float) -> void:
	_advance_along_waypoints(token, token.waypoints, delta, token.stats.run_speed)
	var new_cell := _screen_to_cell(token.global_position)
	if new_cell != token.cell and _is_walkable(new_cell):
		token.cell = new_cell
		_update_vision()
	if token.manual_order_active and token.waypoints.is_empty():
		token.manual_order_active = false
		if token == selected_creature:
			status_text = "%s reached the selected position." % _creature_label(token)


func _advance_along_waypoints(
	token: CreatureToken, waypoints: Array[Vector2], time_step: float, movement_speed: float
) -> void:
	token.is_moving = false
	var remaining_distance := movement_speed * time_step
	var attempted_stationary_repath := false
	while remaining_distance > 0.0 and not waypoints.is_empty():
		var destination := waypoints[0]
		var to_destination := destination - token.global_position
		var distance := to_destination.length()
		if distance < 0.01:
			token.global_position = destination
			waypoints.pop_front()
			continue

		var step_distance := minf(remaining_distance, minf(distance, MAX_MOVEMENT_STEP))
		if distance <= step_distance and _can_advance_to(token, destination):
			token.global_position = destination
			token.is_moving = true
			remaining_distance -= distance
			waypoints.pop_front()
			continue

		var desired_direction := to_destination / distance
		var desired_position := token.global_position + desired_direction * step_distance
		if not attempted_stationary_repath and not _can_advance_to(token, desired_position):
			attempted_stationary_repath = true
			if _repath_around_stationary_creature(token, waypoints):
				continue

		var direction := Vector2.ZERO
		var avoidance_directions := _movement_avoidance_directions(
			token, desired_direction, movement_speed
		)
		var can_yield_backward := (
			avoidance_directions.size() > 1
			and avoidance_directions[-1].dot(-desired_direction) > 0.99
		)
		for candidate_index in range(avoidance_directions.size()):
			if can_yield_backward and candidate_index == avoidance_directions.size() - 1:
				continue
			var candidate_direction := avoidance_directions[candidate_index]
			var candidate_position := token.global_position + candidate_direction * step_distance
			if not _can_traverse_position(token, candidate_position):
				continue
			if _can_advance_to(token, candidate_position):
				direction = candidate_direction
				break
		if direction.is_zero_approx():
			if can_yield_backward:
				var reverse_direction := -desired_direction
				if _can_advance_to(
					token, token.global_position + reverse_direction * step_distance
				):
					direction = reverse_direction
				else:
					break
			if direction.is_zero_approx():
				break

		token.movement_direction = direction
		token.global_position += direction * step_distance
		token.is_moving = true
		remaining_distance -= step_distance
		if token.global_position.distance_to(destination) < 0.01:
			token.global_position = destination
			waypoints.pop_front()


func _movement_avoidance_directions(
	token: CreatureToken, desired_direction: Vector2, movement_speed: float
) -> Array[Vector2]:
	var best_other: CreatureToken
	var best_side := Vector2.ZERO
	var best_urgency := 0.0
	var best_should_back_up := false
	var own_velocity := desired_direction * movement_speed
	var own_priority := _movement_priority(token)
	var combat_target: CreatureToken
	if not token.manual_order_active:
		combat_target = _nearest_enemy(token)

	for other in _all_live_creatures():
		if other == token or other == combat_target or not other.visible:
			continue
		var other_route_direction := _route_direction_for(other)
		var other_is_moving := not other_route_direction.is_zero_approx()
		var other_velocity := Vector2.ZERO
		if other_is_moving:
			var other_speed := (
				other.stats.walk_speed
				if other == mole_token
				else other.stats.run_speed
			)
			other_velocity = other_route_direction * other_speed

		var relative_position := other.global_position - token.global_position
		var relative_velocity := other_velocity - own_velocity
		var relative_speed_squared := relative_velocity.length_squared()
		var closest_time := 0.0
		if relative_speed_squared > 0.001:
			closest_time = clampf(
				-relative_position.dot(relative_velocity) / relative_speed_squared,
				0.0,
				CREATURE_AVOIDANCE_HORIZON
			)
		var closest_distance := (
			relative_position + relative_velocity * closest_time
		).length()
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		var current_distance := relative_position.length()
		if (
			current_distance > minimum_distance + CREATURE_AVOIDANCE_MARGIN * 2.0
			and relative_position.dot(relative_velocity) > 0.0
		):
			_clear_avoidance_side(token, other)
		if current_distance <= minimum_distance:
			if relative_position.dot(relative_velocity) >= 0.0:
				continue
		elif closest_time <= 0.0 or closest_distance >= minimum_distance + CREATURE_AVOIDANCE_MARGIN:
			continue

		var other_priority := _movement_priority(other)
		var priority_difference := own_priority - other_priority
		var side_direction: Vector2
		var should_back_up := false
		if not other_is_moving:
			side_direction = _avoidance_side_direction(token, other, desired_direction)
			should_back_up = true
		elif absf(priority_difference) <= CREATURE_PRIORITY_TIE_THRESHOLD:
			var first := token
			var second := other
			if first.get_instance_id() > second.get_instance_id():
				first = other
				second = token
			side_direction = _avoidance_side_direction(token, other, desired_direction, true)
			should_back_up = token == second
		elif priority_difference < 0.0:
			side_direction = _avoidance_side_direction(token, other, desired_direction)
			should_back_up = true
		else:
			continue

		var clearance := clampf(
			(minimum_distance + CREATURE_AVOIDANCE_MARGIN - closest_distance)
			/ CREATURE_AVOIDANCE_MARGIN,
			0.0,
			1.0
		)
		var time_urgency := 1.0 - closest_time / CREATURE_AVOIDANCE_HORIZON
		var urgency := clearance * maxf(0.35, time_urgency)
		if urgency <= best_urgency:
			continue
		best_urgency = urgency
		best_other = other
		best_side = side_direction
		best_should_back_up = should_back_up

	if best_other == null:
		var desired_only: Array[Vector2] = [desired_direction]
		return desired_only
	var lateral_weight := 1.5 * best_urgency
	var preferred := (desired_direction + best_side * lateral_weight).normalized()
	var alternate := (desired_direction - best_side * lateral_weight).normalized()
	var candidates: Array[Vector2] = [preferred, alternate, best_side, -best_side, desired_direction]
	var unique_candidates: Array[Vector2] = []
	for candidate in candidates:
		if not unique_candidates.has(candidate):
			unique_candidates.append(candidate)
	if best_should_back_up:
		unique_candidates.append(-desired_direction)
	return unique_candidates


func _repath_around_stationary_creature(
	token: CreatureToken, waypoints: Array[Vector2]
) -> bool:
	if waypoints.is_empty():
		return false
	var segment := waypoints[0] - token.global_position
	if segment.length_squared() < 0.001:
		return false
	var start_cell := _screen_to_cell(token.global_position)
	var destination_cell := _screen_to_cell(waypoints[-1])
	var combat_target: CreatureToken
	if not token.manual_order_active:
		combat_target = _nearest_enemy(token)
	for other in _all_live_creatures():
		if (
			other == token
			or other == combat_target
			or not other.visible
			or other.is_moving
		):
			continue
		var other_position := other.global_position
		var closest_t := clampf(
			(other_position - token.global_position).dot(segment) / segment.length_squared(),
			0.0,
			1.0
		)
		var closest_position := token.global_position + segment * closest_t
		var clearance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		if closest_position.distance_to(other_position) > clearance:
			continue
		var blocked_cell := _screen_to_cell(other_position)
		var route := _find_path(start_cell, destination_cell, blocked_cell)
		if route.is_empty():
			continue
		var replacement := _smooth_route_from(token.global_position, route, blocked_cell)
		if replacement.is_empty():
			continue
		replacement[-1] = waypoints[-1]
		waypoints.clear()
		waypoints.append_array(replacement)
		token.cell = start_cell
		return true
	return false


func _route_direction_for(token: CreatureToken) -> Vector2:
	if token.waypoints.is_empty():
		return Vector2.ZERO
	return (token.waypoints[0] - token.global_position).normalized()


func _movement_priority(token: CreatureToken) -> float:
	return (
		token.stats.physical_diameter_m * 10.0
		+ token.stats.run_speed * 0.02
		+ token.stats.aggression * 20.0
	)


func _avoidance_side_direction(
	token: CreatureToken,
	other: CreatureToken,
	forward: Vector2,
	use_pair_axis: bool = false
) -> Vector2:
	var first := token
	var second := other
	if first.get_instance_id() > second.get_instance_id():
		first = other
		second = token
	var second_id := second.get_instance_id()
	if not first.avoidance_sides.has(second_id):
		var axis := forward
		if use_pair_axis:
			axis = _route_direction_for(first)
			if axis.is_zero_approx():
				axis = first.movement_direction
			if axis.is_zero_approx():
				axis = forward
		var side := axis.orthogonal()
		if randf() < 0.5:
			side = -side
		first.avoidance_sides[second_id] = side
	var pair_side: Vector2 = first.avoidance_sides[second_id]
	return pair_side if token == first else -pair_side


func _clear_avoidance_side(token: CreatureToken, other: CreatureToken) -> void:
	var first := token
	var second := other
	if first.get_instance_id() > second.get_instance_id():
		first = other
		second = token
	first.avoidance_sides.erase(second.get_instance_id())


func _can_advance_to(token: CreatureToken, candidate_position: Vector2) -> bool:
	if not _can_traverse_position(token, candidate_position):
		return false

	for other in _all_live_creatures():
		if other == token or not other.visible:
			continue
		var minimum_distance := (
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
		)
		var current_distance := token.global_position.distance_to(other.global_position)
		var candidate_distance := candidate_position.distance_to(other.global_position)
		if candidate_distance < minimum_distance and candidate_distance < current_distance:
			return false
	return true


func _can_traverse_position(token: CreatureToken, candidate_position: Vector2) -> bool:
	var current_cell := _screen_to_cell(token.global_position)
	var candidate_cell := _screen_to_cell(candidate_position)
	if current_cell == candidate_cell:
		if not _is_walkable(candidate_cell) and not (
			_object_blocks_movement(current_cell) and token.cell == current_cell
		):
			return false
	elif not _can_traverse(current_cell, candidate_cell):
		return false
	return true


func _nearest_enemy(token: CreatureToken) -> CreatureToken:
	var nearest: CreatureToken
	var nearest_distance := INF
	var nearest_mole: CreatureToken
	var nearest_melee_enemy: CreatureToken
	var nearest_melee_distance := INF
	for candidate in _all_live_creatures():
		if (
			candidate == token
			or candidate.is_dead
			or candidate.is_exiting_gate
			or not candidate.visible
			or candidate.definition.faction == token.definition.faction
		):
			continue
		if not _can_detect_creature(token, candidate):
			continue
		var distance := token.global_position.distance_squared_to(candidate.global_position)
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = candidate
		if token.definition.id == &"halfling" and candidate.definition.id == &"magic_mole":
			nearest_mole = candidate
		if _is_within_attack_range(token, candidate) and distance < nearest_melee_distance:
			nearest_melee_distance = distance
			nearest_melee_enemy = candidate
	if token.definition.id == &"halfling":
		# It pursues the Mole, but defends itself if a Goblin reaches dagger range.
		if nearest_melee_enemy != null:
			return nearest_melee_enemy
		if nearest_mole != null:
			return nearest_mole
	return nearest


func _can_detect_creature(observer: CreatureToken, candidate: CreatureToken) -> bool:
	var cell_offset: Vector2i = candidate.cell - observer.cell
	var vision_radius: int = observer.definition.vision_radius
	if cell_offset.length_squared() > vision_radius * vision_radius:
		return false
	return _has_line_of_sight(observer.cell, candidate.cell)


func _is_within_attack_range(attacker: CreatureToken, target: CreatureToken) -> bool:
	var attack := attacker.definition.attack
	if attack == null:
		return false
	var reach := attack.range_pixels + attacker.physical_radius_pixels + target.physical_radius_pixels
	return attacker.global_position.distance_squared_to(target.global_position) <= reach * reach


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
	for offset in PATH_DIRECTIONS:
		var current_cell: Vector2i = target.cell + offset
		if current_cell == token.cell and _can_traverse(target.cell, current_cell):
			return current_cell

	var best_cell := NO_CELL
	var best_distance := INF
	for offset in PATH_DIRECTIONS:
		var candidate: Vector2i = target.cell + offset
		if not _can_traverse(target.cell, candidate):
			continue
		var distance := token.global_position.distance_squared_to(_cell_to_screen(candidate))
		if distance < best_distance and not _find_path(token.cell, candidate).is_empty():
			best_distance = distance
			best_cell = candidate
	return best_cell


func _combat_approach_position(
	token: CreatureToken, target: CreatureToken, cell: Vector2i
) -> Vector2:
	var center := _cell_to_screen(cell)
	var best_position := center
	var best_distance := INF
	for candidate in _position_candidates_in_cell(cell, center):
		if _screen_to_cell(candidate) != cell or not _has_room_for_creature(token, cell, candidate):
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
			token_visible = visible_cells.has(_screen_to_cell(token.waypoints[-1]))
		token.set_state(token.global_position, token_visible, selected_creature == token)


func _find_adjacent_open_cell(
	gate_cell: Vector2i,
	token: CreatureToken,
	preferred_cell: Vector2i,
	exit_position_out: Array[Vector2]
) -> Vector2i:
	# Orthogonal exits come first; diagonals are used only when the four sides are blocked.
	var candidate_cells: Array[Vector2i] = []
	if preferred_cell != NO_CELL:
		candidate_cells.append(preferred_cell)
	for offset in PATH_DIRECTIONS:
		var candidate: Vector2i = gate_cell + offset
		if not candidate_cells.has(candidate):
			candidate_cells.append(candidate)
	for candidate in candidate_cells:
		if _object_blocks_movement(candidate):
			continue
		if _can_traverse(gate_cell, candidate):
			for position in _position_candidates_in_cell(candidate, _cell_to_screen(candidate)):
				if (
					_screen_to_cell(position) != candidate
					or not _has_room_for_creature(token, candidate, position)
					or not _gate_exit_route_is_clear(token, gate_cell, position)
				):
					continue
				exit_position_out.append(position)
				return candidate
	return NO_CELL


func _gate_exit_route_is_clear(
	token: CreatureToken, gate_cell: Vector2i, destination: Vector2
) -> bool:
	var original_position := token.global_position
	var original_cell := token.cell
	var start_position := _cell_to_screen(gate_cell)
	var route := destination - start_position
	var step_count := maxi(1, ceili(route.length() / MAX_MOVEMENT_STEP))
	token.global_position = start_position
	token.cell = gate_cell
	for step in range(1, step_count + 1):
		var candidate_position := start_position + route * (float(step) / step_count)
		if not _can_advance_to(token, candidate_position):
			token.global_position = original_position
			token.cell = original_cell
			return false
		token.global_position = candidate_position
	token.global_position = original_position
	token.cell = original_cell
	return true


func _find_path(
	start: Vector2i, goal: Vector2i, blocked_cell: Vector2i = NO_CELL
) -> Array[Vector2i]:
	var empty_path: Array[Vector2i] = []
	if start == goal:
		return empty_path
	if goal == blocked_cell or not _is_walkable(goal):
		return empty_path

	var frontier: Array[Vector2i] = [start]
	var previous: Dictionary = {start: NO_CELL}
	var costs: Dictionary = {start: 0.0}
	var visited: Dictionary = {}
	var found := false
	while not frontier.is_empty():
		var best_index := 0
		for index in range(1, frontier.size()):
			if float(costs[frontier[index]]) < float(costs[frontier[best_index]]):
				best_index = index
		var current: Vector2i = frontier.pop_at(best_index)
		if visited.has(current):
			continue
		visited[current] = true
		if current == goal:
			found = true
			break
		for offset in PATH_DIRECTIONS:
			var next_cell: Vector2i = current + offset
			if (
				not _can_traverse(current, next_cell, blocked_cell)
				or visited.has(next_cell)
			):
				continue
			var edge_cost := _cell_to_screen(current).distance_to(_cell_to_screen(next_cell))
			var new_cost := float(costs[current]) + edge_cost
			if new_cost >= float(costs.get(next_cell, 1.0e20)):
				continue
			costs[next_cell] = new_cost
			previous[next_cell] = current
			if not frontier.has(next_cell):
				frontier.append(next_cell)

	if not found:
		return empty_path

	var result: Array[Vector2i] = []
	var cursor := goal
	while cursor != start:
		result.push_front(cursor)
		cursor = previous[cursor]
	return _simplify_path(start, result, blocked_cell)


func _simplify_path(
	start: Vector2i, route: Array[Vector2i], blocked_cell: Vector2i = NO_CELL
) -> Array[Vector2i]:
	var simplified: Array[Vector2i] = []
	var anchor := start
	var index := 0
	while index < route.size():
		var farthest := index
		for candidate in range(route.size() - 1, index - 1, -1):
			if _line_is_clear(anchor, route[candidate], blocked_cell):
				farthest = candidate
				break
		simplified.append(route[farthest])
		anchor = route[farthest]
		index = farthest + 1
	return simplified


func _line_is_clear(
	start: Vector2i, finish: Vector2i, blocked_cell: Vector2i = NO_CELL
) -> bool:
	var line := _grid_line(start, finish)
	for index in range(1, line.size()):
		if not _can_traverse(line[index - 1], line[index], blocked_cell):
			return false
	return true


func _can_traverse(
	from_cell: Vector2i, to_cell: Vector2i, blocked_cell: Vector2i = NO_CELL
) -> bool:
	if to_cell == blocked_cell or not _inside_map(to_cell) or not _is_walkable(to_cell):
		return false
	var dx := to_cell.x - from_cell.x
	var dy := to_cell.y - from_cell.y
	if dx != 0 and dy != 0:
		# Prevent diagonal movement from slipping between two solid rock corners.
		var horizontal_cell := Vector2i(from_cell.x + dx, from_cell.y)
		var vertical_cell := Vector2i(from_cell.x, from_cell.y + dy)
		if (
			horizontal_cell == blocked_cell
			or not _is_walkable(horizontal_cell)
		):
			return false
		if vertical_cell == blocked_cell or not _is_walkable(vertical_cell):
			return false
	return true


func _smooth_route_from(
	start_position: Vector2,
	route_cells: Array[Vector2i],
	blocked_cell: Vector2i = NO_CELL
) -> Array[Vector2]:
	var waypoints: Array[Vector2] = []
	if route_cells.is_empty():
		return waypoints

	var raw_points: Array[Vector2] = [start_position]
	for cell in route_cells:
		raw_points.append(_cell_to_screen(cell))

	# Remove points along a straight run so turns are rounded instead of stopping
	# at every tile center.
	var corners: Array[Vector2] = [raw_points[0]]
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

	for index in range(1, corners.size() - 1):
		var previous := corners[index - 1]
		var corner := corners[index]
		var following := corners[index + 1]
		var radius := minf(24.0, minf(previous.distance_to(corner), corner.distance_to(following)) * 0.48)
		var entry := corner + (previous - corner).normalized() * radius
		var exit_point := corner + (following - corner).normalized() * radius
		waypoints.append(entry)
		for sample in range(1, 9):
			var t := float(sample) / 8.0
			var inverse_t := 1.0 - t
			var point := entry * inverse_t * inverse_t + corner * 2.0 * inverse_t * t + exit_point * t * t
			waypoints.append(point)

	waypoints.append(corners[-1])
	if not _waypoints_are_traversable(start_position, waypoints, blocked_cell):
		waypoints.clear()
		for cell in route_cells:
			waypoints.append(_cell_to_screen(cell))
	return waypoints


func _waypoints_are_traversable(
	start_position: Vector2, waypoints: Array[Vector2], blocked_cell: Vector2i = NO_CELL
) -> bool:
	var previous_cell := _screen_to_cell(start_position)
	if not _is_walkable(previous_cell):
		return false
	for point in waypoints:
		var point_cell := _screen_to_cell(point)
		if (
			point_cell != previous_cell
			and not _line_is_clear(previous_cell, point_cell, blocked_cell)
		):
			return false
		previous_cell = point_cell
	return true


func _cell_to_screen(cell: Vector2i) -> Vector2:
	var view_size := get_viewport_rect().size
	var relative := cell - map_origin
	var iso_x := float(relative.x - relative.y) - float(map_width - map_height) * 0.5
	var iso_y := float(relative.x + relative.y) - float(map_width + map_height - 2) * 0.5
	return Vector2(view_size.x * 0.5 + iso_x * TILE_WIDTH * 0.5, 360.0 + iso_y * TILE_HEIGHT * 0.5)


func _screen_to_cell(point: Vector2) -> Vector2i:
	var view_size := get_viewport_rect().size
	var iso_x := (point.x - view_size.x * 0.5) / (TILE_WIDTH * 0.5) + float(map_width - map_height) * 0.5
	var iso_y := (point.y - 360.0) / (TILE_HEIGHT * 0.5) + float(map_width + map_height - 2) * 0.5
	return map_origin + Vector2i(roundi((iso_x + iso_y) * 0.5), roundi((iso_y - iso_x) * 0.5))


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
	for y in range(map_height):
		for x in range(map_width):
			var target := map_origin + Vector2i(x, y)
			if cells.get(target, "void") == "void":
				continue
			var dx := target.x - source.x
			var dy := target.y - source.y
			if dx * dx + dy * dy > radius * radius:
				continue
			if not _has_line_of_sight(source, target):
				continue
			visible_cells[target] = true


func _has_line_of_sight(source: Vector2i, target: Vector2i) -> bool:
	var ray := _grid_line(source, target)
	# Rock is visible at the edge of sight but blocks vision beyond itself.
	for index in range(1, ray.size() - 1):
		var tile_type: String = cells.get(ray[index], "rock")
		var definition := _terrain_definition(tile_type)
		if tile_type == "void" or definition == null or definition.blocks_vision:
			return false
	return true


func _grid_line(start: Vector2i, finish: Vector2i) -> Array[Vector2i]:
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


func _inside_map(cell: Vector2i) -> bool:
	return cell.x >= map_origin.x and cell.x < map_origin.x + map_width and cell.y >= map_origin.y and cell.y < map_origin.y + map_height
