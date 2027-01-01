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
const TRACKING_DEADZONE_WIDTH_RATIO := 0.6
const TRACKING_DEADZONE_HEIGHT_RATIO := 0.5
const TRACKING_TOP_UI_MARGIN := 132.0
const TRACKING_BOTTOM_UI_MARGIN := 48.0
const MIN_TRACKING_PAN_SPEED := 900.0
const MIN_CREATURE_CLICK_RADIUS := 14.0
const CREATURE_CLICK_PADDING := 12.0
const CREATURE_SEPARATION_GAP := 2.0
const CORNER_BLEND_RADII: Array[float] = [200.0, 120.0, 72.0, 40.0, 24.0, 12.0]
const STEER_ANGLE_DEGREES := 15.0
const STEER_ANGLE_STEPS := 6
const STEER_CREATURE_LOOKAHEAD := 26.0
const STEER_TERRAIN_LOOKAHEAD := 12.0
const STEER_TIE_CROSS := 2.0
const STUCK_CHECK_SECONDS := 0.5
const STUCK_MIN_PROGRESS_RATIO := 0.3
const MAX_STUCK_REPLANS := 3
const CREATURE_PATH_PENALTY := 400.0
const CREATURE_PATH_MARGIN := 2.0
const FINAL_BLOCKED_ARRIVAL_DISTANCE := 24.0
const MAX_MOVEMENT_STEP := 4.0
const WAYPOINT_ARRIVAL_TOLERANCE := 4.0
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

class PathCrowd:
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
	if not target_position.is_finite():
		status_text = "That tile has no safe position for %s." % _creature_label(token)
		return
	if token.global_position.distance_to(target_position) < 1.0:
		status_text = "%s is already there." % _creature_label(token)
		return
	var route := _plan_route(token, destination, target_position)
	if route.is_empty():
		status_text = "That tile is not reachable by %s." % _creature_label(token)
		return
	token.waypoints = route
	token.replan_count = 0
	token.manual_order_active = true
	status_text = "%s is moving to the selected position." % _creature_label(token)


func _available_position_in_cell(
	token: CreatureToken, cell: Vector2i, preferred_position: Vector2
) -> Vector2:
	for candidate in _position_candidates_in_cell(cell, preferred_position):
		if _screen_to_cell(candidate) != cell:
			continue
		if (
			_has_room_for_creature(token, candidate)
			and _has_terrain_clearance(candidate, token.physical_radius_pixels)
		):
			return candidate
	return Vector2.INF


func _position_candidates_in_cell(cell: Vector2i, preferred_position: Vector2) -> Array[Vector2]:
	var center := _cell_to_screen(cell)
	var candidates: Array[Vector2] = [preferred_position]
	for offset in CREATURE_CELL_OFFSETS:
		var candidate := center + offset
		if not candidates.has(candidate):
			candidates.append(candidate)
	return candidates


func _has_room_for_creature(token: CreatureToken, candidate: Vector2) -> bool:
	for other in _all_live_creatures():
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
	var target_position := _available_position_in_cell(mole_token, cell, destination_position)
	if not target_position.is_finite():
		status_text = "That tile has no safe position for the Magic Mole."
		return
	dig_orders.clear()
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	move_into_dug_cell = false
	if mole_token.global_position.distance_to(target_position) < 1.0:
		manual_move_active = false
		mole_token.waypoints.clear()
		status_text = "The Magic Mole is already there."
		return
	var route := _plan_route(mole_token, cell, target_position)
	if route.is_empty():
		manual_move_active = false
		mole_token.waypoints.clear()
		status_text = "No safe path is available to that tile."
		return
	mole_token.waypoints = route
	mole_token.replan_count = 0
	mole_token.is_exiting_gate = false
	manual_move_active = true
	status_text = "The Magic Mole is moving."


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
			var waypoints: Array[Vector2] = []
			if approach != _screen_to_cell(mole_token.global_position):
				waypoints = _plan_route(mole_token, approach, _cell_to_screen(approach))
				if waypoints.is_empty():
					continue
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
	mole_token.global_position = _cell_to_screen(gate_cell)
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
	token.global_position = _cell_to_screen(gate_cell)
	var preferred_exit_cell := NO_CELL
	if (
		mole_present
		and not mole_token.is_dead
		and definition.faction == mole_token.definition.faction
	):
		preferred_exit_cell = _screen_to_cell(mole_token.global_position)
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
	token.global_position = _cell_to_screen(gate_cell)
	token.waypoints = exit_route
	token.is_exiting_gate = true
	token.gate_exit_start_cell = gate_cell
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
				token.gate_exit_start_cell = NO_CELL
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
			token.waypoints.clear()
			if destination == NO_CELL:
				pass
			elif destination == token.cell:
				var approach_position := _combat_approach_position(token, target, destination)
				if (
					approach_position.is_finite()
					and token.global_position.distance_to(approach_position) > 1.0
				):
					token.waypoints = [approach_position]
			else:
				var target_position := _available_position_in_cell(
					token, destination, _cell_to_screen(destination)
				)
				if target_position.is_finite():
					token.waypoints = _plan_route(token, destination, target_position)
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
	while remaining_distance > 0.0 and not waypoints.is_empty():
		var offset := waypoints[0] - token.global_position
		var distance := offset.length()
		var is_final := waypoints.size() == 1
		if distance < 0.01 or (not is_final and distance <= WAYPOINT_ARRIVAL_TOLERANCE * 0.5):
			waypoints.pop_front()
			continue
		var step_distance := minf(remaining_distance, minf(distance, MAX_MOVEMENT_STEP))
		var direction := _steer_direction(token, offset / distance, step_distance)
		if direction.is_zero_approx():
			if is_final and distance <= FINAL_BLOCKED_ARRIVAL_DISTANCE:
				waypoints.clear()
			break
		token.movement_direction = direction
		token.global_position += direction * step_distance
		token.is_moving = true
		remaining_distance -= step_distance
		_release_gate_exit(token)
	if waypoints.is_empty():
		token.replan_count = 0
	_update_stuck_state(token, movement_speed, time_step)


func _release_gate_exit(token: CreatureToken) -> void:
	if (
		token.gate_exit_start_cell != NO_CELL
		and _has_terrain_clearance(token.global_position, token.physical_radius_pixels)
	):
		token.gate_exit_start_cell = NO_CELL


# Picks the direction closest to the desired heading that can be taken now and
# keeps a short corridor ahead clear of terrain and other creatures.
func _steer_direction(
	token: CreatureToken, desired_direction: Vector2, step_distance: float
) -> Vector2:
	var combat_target: CreatureToken
	if not token.manual_order_active and not token.is_exiting_gate:
		combat_target = _nearest_enemy(token)
	var blocker := _creature_blocking_corridor(token, desired_direction, combat_target)
	var turn_sign := _steer_turn_sign(token, desired_direction, blocker)
	for index in range(STEER_ANGLE_STEPS * 2 + 1):
		var direction := desired_direction
		var side := turn_sign * (1 if index % 2 == 1 else -1)
		if index > 0:
			var angle := deg_to_rad(STEER_ANGLE_DEGREES * ceili(index / 2.0))
			direction = desired_direction.rotated(angle * side)
		if not _can_step(token, direction, step_distance):
			continue
		if index > 0 and not _segment_has_terrain_clearance(
			token.global_position,
			token.global_position + direction * STEER_TERRAIN_LOOKAHEAD,
			token.physical_radius_pixels,
			token.gate_exit_start_cell
		):
			continue
		if _creature_blocking_corridor(token, direction, combat_target) != null:
			continue
		if index > 0:
			token.steer_sign = side
		return direction
	return Vector2.ZERO


func _steer_turn_sign(
	token: CreatureToken, desired_direction: Vector2, blocker: CreatureToken
) -> int:
	if blocker == null:
		return token.steer_sign if token.steer_sign != 0 else 1
	var cross := desired_direction.cross(blocker.global_position - token.global_position)
	if absf(cross) > STEER_TIE_CROSS:
		return -1 if cross > 0.0 else 1
	return token.steer_sign if token.steer_sign != 0 else 1


func _creature_blocking_corridor(
	token: CreatureToken, direction: Vector2, ignored: CreatureToken
) -> CreatureToken:
	var start := token.global_position
	var finish := start + direction * STEER_CREATURE_LOOKAHEAD
	var nearest: CreatureToken
	var nearest_distance := INF
	for other in _all_live_creatures():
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
		elif _distance_squared_to_segment(other.global_position, start, finish) >= (
			minimum_distance * minimum_distance
		):
			continue
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = other
	return nearest


func _can_step(token: CreatureToken, direction: Vector2, step_distance: float) -> bool:
	var candidate_position := token.global_position + direction * step_distance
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
		var candidate_distance := candidate_position.distance_to(other.global_position)
		if (
			candidate_distance < minimum_distance
			and candidate_distance < token.global_position.distance_to(other.global_position)
		):
			return false
	return true


func _update_stuck_state(token: CreatureToken, movement_speed: float, time_step: float) -> void:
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
	if _ask_idle_creature_to_make_way(token):
		return
	token.replan_count += 1
	if token.replan_count > MAX_STUCK_REPLANS or not _replan_around_creatures(token):
		token.waypoints.clear()
		token.replan_count = 0
		if token == selected_creature:
			status_text = "%s cannot find a way past." % _creature_label(token)


# A creature standing still in the way steps aside, like a person in a corridor.
func _ask_idle_creature_to_make_way(token: CreatureToken) -> bool:
	var goal: Vector2 = token.waypoints[-1]
	var heading := (token.waypoints[0] - token.global_position).normalized()
	var blocker: CreatureToken
	var blocker_distance := INF
	for other in _all_live_creatures():
		if other == token or not other.visible or not _is_idle(other):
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
			if _distance_squared_to_segment(candidate, token.global_position, lane_end) < clearance * clearance:
				continue
			if not _can_traverse_position(blocker, candidate) or not _has_room_for_creature(blocker, candidate):
				continue
			if not _segment_has_terrain_clearance(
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
				_can_traverse_position(blocker, candidate)
				and _has_room_for_creature(blocker, candidate)
				and _segment_has_terrain_clearance(
					blocker.global_position, candidate, blocker.physical_radius_pixels
				)
			):
				best = candidate
	if not best.is_finite():
		return false
	blocker.waypoints = [best]
	if blocker != mole_token:
		blocker.manual_order_active = true
	else:
		manual_move_active = true
	return true


func _is_idle(token: CreatureToken) -> bool:
	if not token.waypoints.is_empty() or token.is_exiting_gate or token.manual_order_active:
		return false
	if token == mole_token:
		return active_dig_cell == NO_CELL and not manual_move_active and not move_into_dug_cell
	return true


# Routes that squeeze past another creature are penalised rather than forbidden,
# so a blocked creature prefers the long way round but can still go through when
# nothing else exists.
func _replan_around_creatures(token: CreatureToken) -> bool:
	var target_position: Vector2 = token.waypoints[-1]
	var crowd := PathCrowd.new()
	crowd.start_position = token.global_position
	crowd.penalty = CREATURE_PATH_PENALTY
	for other in _all_live_creatures():
		if other == token or not other.visible:
			continue
		crowd.positions.append(other.global_position)
		crowd.clearances.append(
			token.physical_radius_pixels
			+ other.physical_radius_pixels
			+ CREATURE_SEPARATION_GAP
			+ CREATURE_PATH_MARGIN
		)
	var replacement := _plan_route(
		token, _screen_to_cell(target_position), target_position, crowd
	)
	if replacement.is_empty():
		return false
	token.waypoints.clear()
	token.waypoints.append_array(replacement)
	return true


func _plan_route(
	token: CreatureToken,
	destination_cell: Vector2i,
	target_position: Vector2,
	crowd: PathCrowd = null
) -> Array[Vector2]:
	var empty_route: Array[Vector2] = []
	var start_cell := _screen_to_cell(token.global_position)
	if start_cell == destination_cell:
		var direct_route: Array[Vector2] = [target_position]
		return direct_route
	# Straight-line shortcuts are checked from cell centres, so a creature that is
	# off-centre can fail smoothing; the full cell route is the reliable fallback.
	for simplify in [true, false]:
		var route := _find_path(
			start_cell, destination_cell, token.physical_radius_pixels, crowd, simplify
		)
		if route.is_empty():
			return empty_route
		var waypoints := _smooth_route_from(
			token.global_position,
			route,
			token.physical_radius_pixels,
			target_position,
			crowd
		)
		if not waypoints.is_empty():
			waypoints[-1] = target_position
			return waypoints
	return empty_route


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
	return _has_terrain_clearance(
		candidate_position, token.physical_radius_pixels, token.gate_exit_start_cell
	)


func _has_terrain_clearance(
	position: Vector2, radius: float, allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	var center_cell := _screen_to_cell(position)
	for x_offset in range(-2, 3):
		for y_offset in range(-2, 3):
			var cell := center_cell + Vector2i(x_offset, y_offset)
			if allowed_blocked_cell != NO_CELL and cell == allowed_blocked_cell:
				continue
			if _is_walkable(cell):
				continue
			if _circle_overlaps_cell_diamond(position, radius, cell):
				return false
	return true


func _circle_overlaps_cell_diamond(position: Vector2, radius: float, cell: Vector2i) -> bool:
	var center := _cell_to_screen(cell)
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
		_distance_squared_to_segment(position, top, right) < radius_squared
		or _distance_squared_to_segment(position, right, bottom) < radius_squared
		or _distance_squared_to_segment(position, bottom, left) < radius_squared
		or _distance_squared_to_segment(position, left, top) < radius_squared
	)


func _distance_squared_to_segment(point: Vector2, start: Vector2, finish: Vector2) -> float:
	var segment := finish - start
	var projection := clampf(
		(point - start).dot(segment) / segment.length_squared(), 0.0, 1.0
	)
	return point.distance_squared_to(start + segment * projection)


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
		if (
			distance < best_distance
			and not _find_path(token.cell, candidate, token.physical_radius_pixels).is_empty()
		):
			best_distance = distance
			best_cell = candidate
	return best_cell


func _combat_approach_position(
	token: CreatureToken, target: CreatureToken, cell: Vector2i
) -> Vector2:
	var center := _cell_to_screen(cell)
	var best_position := Vector2.INF
	var best_distance := INF
	for candidate in _position_candidates_in_cell(cell, center):
		if (
			_screen_to_cell(candidate) != cell
			or not _has_room_for_creature(token, candidate)
			or not _has_terrain_clearance(candidate, token.physical_radius_pixels)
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
			token_visible = visible_cells.has(_screen_to_cell(token.waypoints[-1]))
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
					or not _has_room_for_creature(token, position)
					or not _has_terrain_clearance(position, token.physical_radius_pixels)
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
	var start_position := _cell_to_screen(gate_cell)
	var direct_route: Array[Vector2] = [destination]
	if _waypoints_are_traversable(start_position, direct_route, physical_radius):
		return direct_route
	return empty_route


func _find_path(
	start: Vector2i,
	goal: Vector2i,
	physical_radius: float = 0.0,
	crowd: PathCrowd = null,
	simplify: bool = true
) -> Array[Vector2i]:
	var empty_path: Array[Vector2i] = []
	if start == goal:
		return empty_path
	if not _is_walkable(goal):
		return empty_path

	var frontier: Array[Vector2i] = [start]
	var previous: Dictionary = {start: NO_CELL}
	var costs: Dictionary = {start: 0.0}
	var visited: Dictionary = {}
	var found := false
	var allowed_start_cell := start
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
				not _can_traverse(current, next_cell, physical_radius, allowed_start_cell)
				or visited.has(next_cell)
			):
				continue
			var edge_cost := _cell_to_screen(current).distance_to(_cell_to_screen(next_cell))
			var new_cost := float(costs[current]) + edge_cost
			if crowd != null and crowd.blocks_segment(
				crowd.start_position if current == start else _cell_to_screen(current),
				_cell_to_screen(next_cell)
			):
				new_cost += crowd.penalty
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
	if not simplify:
		return result
	return _simplify_path(start, result, physical_radius, allowed_start_cell, crowd)


func _simplify_path(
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
		for candidate in range(route.size() - 1, index - 1, -1):
			if crowd != null and crowd.blocks_segment(
				crowd.start_position if anchor == start else _cell_to_screen(anchor),
				_cell_to_screen(route[candidate])
			):
				continue
			if _line_is_clear(anchor, route[candidate], physical_radius, allowed_start_cell):
				farthest = candidate
				break
		simplified.append(route[farthest])
		anchor = route[farthest]
		index = farthest + 1
	return simplified


func _line_is_clear(
	start: Vector2i,
	finish: Vector2i,
	physical_radius: float = 0.0,
	allowed_start_cell: Vector2i = NO_CELL
) -> bool:
	var line := _grid_line(start, finish)
	for index in range(1, line.size()):
		if not _can_traverse(line[index - 1], line[index], physical_radius, allowed_start_cell):
			return false
	return true


func _can_traverse(
	from_cell: Vector2i,
	to_cell: Vector2i,
	physical_radius: float = 0.0,
	allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	if not _inside_map(to_cell) or not _is_walkable(to_cell):
		return false
	var dx := to_cell.x - from_cell.x
	var dy := to_cell.y - from_cell.y
	if dx != 0 and dy != 0:
		# Prevent diagonal movement from slipping between two solid rock corners.
		var horizontal_cell := Vector2i(from_cell.x + dx, from_cell.y)
		var vertical_cell := Vector2i(from_cell.x, from_cell.y + dy)
		if not _is_walkable(horizontal_cell) or not _is_walkable(vertical_cell):
			return false
	if physical_radius <= 0.0:
		return true
	return _segment_has_terrain_clearance(
		_cell_to_screen(from_cell),
		_cell_to_screen(to_cell),
		physical_radius,
		allowed_blocked_cell
	)


func _segment_has_terrain_clearance(
	start: Vector2,
	finish: Vector2,
	radius: float,
	allowed_blocked_cell: Vector2i = NO_CELL
) -> bool:
	var segment := finish - start
	var sample_count := maxi(1, ceili(segment.length() / MAX_MOVEMENT_STEP))
	for sample in range(sample_count + 1):
		var position := start + segment * (float(sample) / sample_count)
		if not _has_terrain_clearance(position, radius, allowed_blocked_cell):
			return false
	return true


func _smooth_route_from(
	start_position: Vector2,
	route_cells: Array[Vector2i],
	physical_radius: float,
	target_position: Vector2 = Vector2.INF,
	crowd: PathCrowd = null
) -> Array[Vector2]:
	var waypoints: Array[Vector2] = []
	if route_cells.is_empty():
		return waypoints

	var raw_points: Array[Vector2] = [start_position]
	for cell in route_cells:
		raw_points.append(_cell_to_screen(cell))
	if target_position.is_finite():
		raw_points[-1] = target_position
	var pulled := _pull_string(raw_points, physical_radius, crowd)

	# Remove points along a straight run so turns are rounded instead of stopping
	# at every tile center.
	var corners: Array[Vector2] = [raw_points[0]]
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
		waypoints = _round_corners(corners, max_radius)
		if _waypoints_are_traversable(start_position, waypoints, physical_radius):
			return waypoints
	waypoints = pulled.slice(1)
	if not _waypoints_are_traversable(start_position, waypoints, physical_radius):
		waypoints.clear()
		for cell in route_cells:
			waypoints.append(_cell_to_screen(cell))
	if not _waypoints_are_traversable(start_position, waypoints, physical_radius):
		waypoints.clear()
	return waypoints


# Walks the cell route but cuts straight across open ground: each leg goes to the
# farthest route point that is still terrain-safe, so paths are not tied to cell
# centres.
func _pull_string(
	points: Array[Vector2], physical_radius: float, crowd: PathCrowd
) -> Array[Vector2]:
	var result: Array[Vector2] = [points[0]]
	var anchor_index := 0
	while anchor_index < points.size() - 1:
		var next_index := anchor_index + 1
		for candidate in range(points.size() - 1, anchor_index, -1):
			var from_point := result[-1]
			var to_point := points[candidate]
			if crowd != null and crowd.blocks_segment(from_point, to_point):
				continue
			var leg: Array[Vector2] = [to_point]
			if _waypoints_are_traversable(from_point, leg, physical_radius):
				next_index = candidate
				break
		result.append(points[next_index])
		anchor_index = next_index
	return result


func _round_corners(corners: Array[Vector2], max_radius: float) -> Array[Vector2]:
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


func _waypoints_are_traversable(
	start_position: Vector2, waypoints: Array[Vector2], physical_radius: float = 0.0
) -> bool:
	var start_cell := _screen_to_cell(start_position)
	var allowed_start_cell := (
		start_cell if _object_blocks_movement(start_cell) else NO_CELL
	)
	var previous_cell := start_cell
	var previous_position := start_position
	var has_left_start_cell := false
	for point in waypoints:
		var segment := point - previous_position
		var sample_count := maxi(1, ceili(segment.length() / MAX_MOVEMENT_STEP))
		for sample in range(1, sample_count + 1):
			var position := previous_position + segment * (float(sample) / sample_count)
			var current_cell := _screen_to_cell(position)
			if not _has_terrain_clearance(position, physical_radius, allowed_start_cell):
				return false
			if current_cell == previous_cell:
				if not _is_walkable(current_cell) and not (
					not has_left_start_cell
					and current_cell == start_cell
					and _object_blocks_movement(start_cell)
				):
					return false
			elif not _can_traverse(previous_cell, current_cell):
				return false
			if current_cell != start_cell:
				has_left_start_cell = true
			previous_cell = current_cell
		previous_position = point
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
