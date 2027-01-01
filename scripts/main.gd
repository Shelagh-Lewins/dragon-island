extends Node2D

const TILE_WIDTH := 72.0
const TILE_HEIGHT := 36.0
const MOLE_ARRIVAL_SECONDS := 5.0
const GOBLIN_ARRIVAL_SECONDS := 10.0
const HALFLING_ARRIVAL_SECONDS := 20.0
const SPAWN_RETRY_SECONDS := 0.5
const COMBAT_REPATH_SECONDS := 0.05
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
var mole_cell := Vector2i(3, 5)
var mole_position := Vector2.ZERO
var mole_present := false
var mole_spawned := false
var mole_exiting_gate := false
var mole_arrival_remaining := MOLE_ARRIVAL_SECONDS
var goblin_arrival_remaining := GOBLIN_ARRIVAL_SECONDS
var halfling_arrival_remaining := HALFLING_ARRIVAL_SECONDS
var goblin_spawned := false
var halfling_spawned := false
var halfling_timer_started := false
var movement_path: Array[Vector2i] = []
var movement_waypoints: Array[Vector2] = []
var active_dig_cell := NO_CELL
var dig_progress := 0.0
var move_into_dug_cell := false
var manual_move_active := false
var selected_creature: CreatureToken
var paused := false
var speed_index := 0
var speed_options: Array[float] = [1.0, 2.0, 3.0]
var glow_crystals := 0
var status_text := "Click the Magic Mole to select it before giving an order."
var game_outcome := ""
@onready var level_tiles: TileMapLayer = $Level/Terrain/LevelTiles
@onready var object_layer: TileMapLayer = $Level/Objects
@onready var mole_token: CreatureToken = $Level/Creatures/MagicMoleToken
@export var level_display_name := "Underhill"


func _ready() -> void:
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
	var found_denizen_gate := false
	for child in object_layer.get_children():
		if not child is GateObject:
			continue
		var gate := child as GateObject
		var gate_cell := object_layer.local_to_map(object_layer.to_local(gate.global_position))
		gate_objects[gate_cell] = gate
		gate.set_runtime_position(_cell_to_screen(gate_cell))
		if not found_denizen_gate and gate.definition != null and gate.definition.faction == &"denizen":
			mole_cell = gate_cell
			found_denizen_gate = true
	mole_token.initialize(mole_definition, mole_cell)
	resource_cells[map_origin + Vector2i(6, 5)] = "Glow crystal"
	mole_position = _cell_to_screen(mole_cell)
	_sync_creature_layer()
	status_text = "A Magic Mole will arrive from the Denizen Gate in about five seconds."
	_update_vision()
	queue_redraw()


func _process(delta: float) -> void:
	if paused or not game_outcome.is_empty():
		return
	_process_arrival_timers(delta)
	if not mole_spawned:
		mole_arrival_remaining -= delta * speed_options[speed_index]
		if mole_arrival_remaining <= 0.0:
			_try_spawn_mole_from_gate()
		_sync_creature_layer()
		queue_redraw()
		return

	_process_mole(delta)
	_process_combat_creatures(delta)

	_sync_creature_layer()
	queue_redraw()


func _process_mole(delta: float) -> void:
	if not mole_present or mole_token.is_dead:
		return
	var remaining_distance: float = mole_token.stats.walk_speed * speed_options[speed_index] * delta
	while remaining_distance > 0.0 and not movement_waypoints.is_empty():
		var destination := movement_waypoints[0]
		var distance := mole_position.distance_to(destination)
		if distance <= remaining_distance or distance < 0.01:
			mole_position = destination
			movement_waypoints.pop_front()
			remaining_distance -= distance
		else:
			mole_position += (destination - mole_position).normalized() * remaining_distance
			remaining_distance = 0.0
	mole_token.global_position = mole_position

	var cell_under_mole := _screen_to_cell(mole_position)
	if _inside_map(cell_under_mole) and _is_walkable(cell_under_mole) and cell_under_mole != mole_cell:
		mole_cell = cell_under_mole
		mole_token.cell = mole_cell
		_update_vision()

	if movement_waypoints.is_empty():
		movement_path.clear()
		if mole_exiting_gate:
			mole_exiting_gate = false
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
			status_text = "The Magic Mole reached the selected tile."
			if not dig_orders.is_empty():
				_assign_next_dig()
		elif not dig_orders.is_empty():
			_assign_next_dig()


func _draw() -> void:
	var view_size := get_viewport_rect().size
	draw_rect(Rect2(Vector2.ZERO, view_size), Color("172027"))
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
	var tile_type: String = cells.get(cell, "rock")
	return _is_walkable_type(tile_type)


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
		draw_string(font, Vector2(view_size.x - 650, 78), "Halfling waiting: clear an open tile beside its Gate.", HORIZONTAL_ALIGNMENT_RIGHT, 630, 14, Color("ffd166"))

	_draw_button(Rect2(20, 88, 116, 32), "PAUSE" if not paused else "RESUME", paused)
	_draw_button(Rect2(146, 88, 124, 32), "Speed: %.0fx" % speed_options[speed_index], false)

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


func _draw_button(rect: Rect2, label: String, active: bool) -> void:
	var fill := Color("795f43") if active else Color("29363b")
	draw_rect(rect, fill)
	draw_rect(rect, Color("84938a"), false, 1.0)
	draw_string(ThemeDB.fallback_font, rect.position + Vector2(10, 21), label, HORIZONTAL_ALIGNMENT_LEFT, rect.size.x - 16, 13, Color("f2e8d5"))


func _input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	if event.button_index != MOUSE_BUTTON_LEFT or not event.pressed:
		return
	if not game_outcome.is_empty():
		return

	var click: Vector2 = event.position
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
	var clicked_creature := _creature_at_position(click)
	if clicked_creature != null:
		selected_creature = null if selected_creature == clicked_creature else clicked_creature
		_sync_creature_layer()
		status_text = "%s selected. Click open ground to move it." % _creature_label(selected_creature) if selected_creature != null else "%s deselected." % _creature_label(clicked_creature)
		queue_redraw()
		return
	if selected_creature == null:
		status_text = "Select the Magic Mole or Goblin before giving it an order."
		queue_redraw()
		return
	if selected_creature == mole_token and mole_exiting_gate:
		status_text = "The Magic Mole is stepping clear of the Denizen Gate."
		queue_redraw()
		return
	if click.y < 132 or click.y > get_viewport_rect().size.y - 48:
		return

	var cell := _screen_to_cell(click)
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
		_move_mole_to(cell)
	else:
		_move_combat_creature_to(selected_creature, cell)
	queue_redraw()


func _creature_at_position(point: Vector2) -> CreatureToken:
	if mole_present and not mole_token.is_dead and point.distance_to(mole_position) <= 26.0:
		return mole_token
	for token in creature_tokens:
		if token.is_dead or token.definition.faction != &"denizen" or not token.visible:
			continue
		if point.distance_to(token.global_position) <= 26.0:
			return token
	return null


func _move_combat_creature_to(token: CreatureToken, destination: Vector2i) -> void:
	if _occupied_cells(token).has(destination):
		status_text = "That tile is occupied by another creature."
		return
	if token.cell == destination:
		status_text = "%s is already there." % _creature_label(token)
		return
	var route := _find_path(token.cell, destination)
	if route.is_empty():
		status_text = "That tile is not reachable by %s." % _creature_label(token)
		return
	token.waypoints = _smooth_route_from(token.global_position, route)
	token.manual_order_active = true
	token.repath_remaining = 0.0
	status_text = "%s is moving to the selected tile." % _creature_label(token)


func _toggle_dig_order(cell: Vector2i) -> void:
	if dig_orders.has(cell):
		dig_orders.erase(cell)
		if active_dig_cell == cell:
			active_dig_cell = NO_CELL
			dig_progress = 0.0
			movement_path.clear()
			movement_waypoints.clear()
			_assign_next_dig()
		status_text = "Dig order removed."
		return

	dig_orders.append(cell)
	status_text = "Dig order placed. The Magic Mole will work only on selected rock."
	if active_dig_cell == NO_CELL and not manual_move_active and not move_into_dug_cell:
		_assign_next_dig()


func _move_mole_to(cell: Vector2i) -> void:
	if not _is_walkable(cell):
		return
	dig_orders.clear()
	active_dig_cell = NO_CELL
	dig_progress = 0.0
	move_into_dug_cell = false
	movement_path = _find_path(mole_cell, cell)
	movement_waypoints = _smooth_route(movement_path)
	manual_move_active = not movement_waypoints.is_empty()
	if cell == mole_cell:
		manual_move_active = false
		status_text = "The Magic Mole is already there."
	elif movement_path.is_empty():
		status_text = "That tile is not reachable."
	else:
		status_text = "The Magic Mole is moving."


func _assign_next_dig() -> void:
	if active_dig_cell != NO_CELL or dig_orders.is_empty() or manual_move_active or move_into_dug_cell:
		return

	var best_cell := NO_CELL
	var best_path: Array[Vector2i] = []
	var best_length := 1_000_000
	for rock_cell in dig_orders:
		if cells.get(rock_cell, "rock") != "rock":
			continue
		for offset in DIG_APPROACH_DIRECTIONS:
			var approach: Vector2i = rock_cell + offset
			if not _is_walkable(approach):
				continue
			var route := _find_path(mole_cell, approach)
			if (route.is_empty() and approach == mole_cell) or not route.is_empty():
				if route.size() < best_length:
					best_cell = rock_cell
					best_path = route
					best_length = route.size()

	if best_cell == NO_CELL:
		status_text = "No selected rock is reachable from the Magic Mole."
		return

	active_dig_cell = best_cell
	movement_path = best_path
	movement_waypoints = _smooth_route(movement_path)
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
	movement_path = [dug_cell]
	movement_waypoints = [_cell_to_screen(dug_cell)]
	move_into_dug_cell = true


func _try_spawn_mole_from_gate() -> void:
	var exit_cell := _find_adjacent_open_cell(mole_cell, {})
	if exit_cell == NO_CELL:
		mole_arrival_remaining = SPAWN_RETRY_SECONDS
		status_text = "The Denizen Gate needs an adjacent open tile for the Magic Mole to emerge."
		return

	var gate_position := _cell_to_screen(mole_cell)
	var exit_position := _cell_to_screen(exit_cell)
	mole_present = true
	mole_spawned = true
	mole_exiting_gate = true
	# Begin just outside the Gate's icon, then finish moving into the neighboring cell.
	mole_position = gate_position.lerp(exit_position, 0.55)
	movement_path = [exit_cell]
	movement_waypoints = [exit_position]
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
	var occupied := _occupied_cells()
	var exit_cell := _find_adjacent_open_cell(gate_cell, occupied)
	if exit_cell == NO_CELL:
		var label := "Goblin" if definition.id == &"goblin" else "Halfling"
		status_text = "The %s is waiting for an open tile beside its Gate." % label
		if definition.id == &"goblin":
			goblin_arrival_remaining = SPAWN_RETRY_SECONDS
		else:
			halfling_arrival_remaining = SPAWN_RETRY_SECONDS
		return false
	var token := definition.scene.instantiate() as CreatureToken
	if token == null:
		push_error("Creature scene for %s does not use CreatureToken." % definition.id)
		return false
	$Level/Creatures.add_child(token)
	token.initialize(definition, gate_cell)
	token.global_position = _cell_to_screen(gate_cell).lerp(_cell_to_screen(exit_cell), 0.55)
	token.waypoints = [_cell_to_screen(exit_cell)]
	token.set_state(token.global_position, visible_cells.has(gate_cell), false)
	creature_tokens.append(token)
	_update_vision()
	var label := "Goblin" if definition.id == &"goblin" else "Halfling"
	status_text = "The %s is emerging from the %s Gate." % [label, "Denizen" if definition.faction == &"denizen" else "Adventurer"]
	return true


func _process_combat_creatures(delta: float) -> void:
	var time_step := delta * speed_options[speed_index]
	for token in creature_tokens:
		if token.is_dead:
			continue
		token.attack_cooldown_remaining = maxf(0.0, token.attack_cooldown_remaining - time_step)
		if token.manual_order_active:
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			continue
		var target := _nearest_enemy(token)
		if target == null:
			if not token.waypoints.is_empty():
				_advance_creature(token, time_step)
			continue
		var attack := token.definition.attack
		if attack != null and token.global_position.distance_to(target.global_position) <= attack.range_pixels:
			token.waypoints.clear()
			if token.attack_cooldown_remaining <= 0.0:
				_perform_attack(token, target)
			continue
		# Replan against the target's latest cell while moving, not just after
		# reaching the previous waypoint.
		token.repath_remaining -= time_step
		if token.repath_remaining <= 0.0:
			token.repath_remaining = COMBAT_REPATH_SECONDS
			var destination := _approach_cell(token, target)
			if destination != NO_CELL:
				var route := _find_path(token.cell, destination)
				token.waypoints = _smooth_route_from(token.global_position, route)
				if token.waypoints.is_empty() and token.cell != destination:
					token.repath_remaining = COMBAT_REPATH_SECONDS
			else:
				token.waypoints.clear()
		if not token.waypoints.is_empty():
			_advance_creature(token, time_step)


func _advance_creature(token: CreatureToken, delta: float) -> void:
	var remaining_distance := token.stats.run_speed * delta
	while remaining_distance > 0.0 and not token.waypoints.is_empty():
		var destination := token.waypoints[0]
		var distance := token.global_position.distance_to(destination)
		if distance <= remaining_distance or distance < 0.01:
			token.global_position = destination
			token.waypoints.pop_front()
			remaining_distance -= distance
		else:
			token.global_position += (destination - token.global_position).normalized() * remaining_distance
			remaining_distance = 0.0
	var new_cell := _screen_to_cell(token.global_position)
	if new_cell != token.cell and _is_walkable(new_cell):
		token.cell = new_cell
		_update_vision()
	if token.manual_order_active and token.waypoints.is_empty():
		token.manual_order_active = false
		if token == selected_creature:
			status_text = "%s reached the selected tile." % _creature_label(token)


func _nearest_enemy(token: CreatureToken) -> CreatureToken:
	var nearest: CreatureToken
	var nearest_distance := INF
	var nearest_mole: CreatureToken
	var nearest_melee_enemy: CreatureToken
	var nearest_melee_distance := INF
	var attack_range := token.definition.attack.range_pixels if token.definition.attack != null else 0.0
	for candidate in _all_live_creatures():
		if candidate == token or candidate.is_dead or candidate.definition.faction == token.definition.faction:
			continue
		var distance := token.global_position.distance_squared_to(candidate.global_position)
		if distance < nearest_distance:
			nearest_distance = distance
			nearest = candidate
		if token.definition.id == &"halfling" and candidate.definition.id == &"magic_mole":
			nearest_mole = candidate
		if distance <= attack_range * attack_range and distance < nearest_melee_distance:
			nearest_melee_distance = distance
			nearest_melee_enemy = candidate
	if token.definition.id == &"halfling":
		# It pursues the Mole, but defends itself if a Goblin reaches dagger range.
		if nearest_melee_enemy != null:
			return nearest_melee_enemy
		if nearest_mole != null:
			return nearest_mole
	return nearest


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
	var defeated := target.receive_damage(damage)
	var attacker_name := _creature_label(attacker)
	var target_name := _creature_label(target)
	if damage <= 0.0:
		status_text = "%s's dagger glances off %s's defence." % [attacker_name, target_name]
	else:
		status_text = "%s hits %s for %.0f damage." % [attacker_name, target_name, damage]
	if defeated:
		target.waypoints.clear()
		if selected_creature == target:
			selected_creature = null
		if target == mole_token:
			mole_present = false
			if selected_creature == mole_token:
				selected_creature = null
			movement_waypoints.clear()
			movement_path.clear()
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
	var best_cell := NO_CELL
	var best_distance := INF
	var occupied := _occupied_cells(token)
	for offset in PATH_DIRECTIONS:
		var candidate: Vector2i = target.cell + offset
		if candidate == token.cell:
			continue
		if occupied.has(candidate) or not _can_traverse(target.cell, candidate):
			continue
		var distance := token.global_position.distance_squared_to(_cell_to_screen(candidate))
		if distance < best_distance and not _find_path(token.cell, candidate).is_empty():
			best_distance = distance
			best_cell = candidate
	return best_cell


func _occupied_cells(except: CreatureToken = null) -> Dictionary:
	var occupied: Dictionary = {}
	for token in _all_live_creatures():
		if token != except:
			occupied[token.cell] = true
	return occupied


func _sync_creature_layer() -> void:
	mole_token.set_state(mole_position, mole_present and not mole_token.is_dead, selected_creature == mole_token and not mole_token.is_dead)
	for token in creature_tokens:
		if token.is_dead:
			token.hide()
			continue
		var token_visible := visible_cells.has(token.cell)
		token.set_state(token.global_position, token_visible, selected_creature == token)


func _find_adjacent_open_cell(gate_cell: Vector2i, occupied_cells: Dictionary) -> Vector2i:
	# Orthogonal exits come first; diagonals are used only when the four sides are blocked.
	for offset in PATH_DIRECTIONS:
		var candidate: Vector2i = gate_cell + offset
		if gate_objects.has(candidate) or occupied_cells.has(candidate):
			continue
		if _can_traverse(gate_cell, candidate):
			return candidate
	return NO_CELL


func _find_path(start: Vector2i, goal: Vector2i) -> Array[Vector2i]:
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
			if not _can_traverse(current, next_cell) or visited.has(next_cell):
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
	return _simplify_path(start, result)


func _simplify_path(start: Vector2i, route: Array[Vector2i]) -> Array[Vector2i]:
	var simplified: Array[Vector2i] = []
	var anchor := start
	var index := 0
	while index < route.size():
		var farthest := index
		for candidate in range(route.size() - 1, index - 1, -1):
			if _line_is_clear(anchor, route[candidate]):
				farthest = candidate
				break
		simplified.append(route[farthest])
		anchor = route[farthest]
		index = farthest + 1
	return simplified


func _line_is_clear(start: Vector2i, finish: Vector2i) -> bool:
	var line := _grid_line(start, finish)
	for index in range(1, line.size()):
		if not _can_traverse(line[index - 1], line[index]):
			return false
	return true


func _can_traverse(from_cell: Vector2i, to_cell: Vector2i) -> bool:
	if not _inside_map(to_cell) or not _is_walkable(to_cell):
		return false
	var dx := to_cell.x - from_cell.x
	var dy := to_cell.y - from_cell.y
	if dx != 0 and dy != 0:
		# Prevent diagonal movement from slipping between two solid rock corners.
		if not _is_walkable(Vector2i(from_cell.x + dx, from_cell.y)):
			return false
		if not _is_walkable(Vector2i(from_cell.x, from_cell.y + dy)):
			return false
	return true


func _smooth_route(route_cells: Array[Vector2i]) -> Array[Vector2]:
	return _smooth_route_from(mole_position, route_cells)


func _smooth_route_from(start_position: Vector2, route_cells: Array[Vector2i]) -> Array[Vector2]:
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
	return waypoints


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
		_reveal_vision_from(mole_cell, mole_definition.vision_radius)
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
