extends SceneTree
# Scenario checks for CreatureBrain on an open 30x30 cave.
# Run: godot --headless --path . --script tests/behaviour/brain_check.gd

var main_node
var failures := 0


func _check(name: String, condition: bool) -> void:
	print(("PASS " if condition else "FAIL "), name)
	if not condition:
		failures += 1


func _spawn(definition: CreatureDefinition, cell: Vector2i) -> CreatureToken:
	var position: Vector2 = main_node.grid.cell_to_screen(cell)
	var token: CreatureToken = definition.scene.instantiate()
	token.initialize(definition, cell, main_node.PIXELS_PER_METER)
	main_node.get_node("Level/Creatures").add_child(token)
	token.global_position = position
	token.cell = cell
	token.visible = true
	main_node.creature_tokens.append(token)
	main_node._update_vision()
	main_node.navigator.rebuild_creature_index()
	return token


func _reset(size: int) -> void:
	for token: CreatureToken in main_node.creature_tokens:
		token.queue_free()
	main_node.creature_tokens.clear()
	var origin: Vector2i = main_node.grid.map_origin
	main_node.cells.clear()
	for y in size:
		for x in size:
			var edge := x == 0 or y == 0 or x == size - 1 or y == size - 1
			main_node.cells[origin + Vector2i(x, y)] = "rock" if edge else "open"
	main_node.grid.configure_map(origin, size, size)
	main_node.gate_objects.clear()
	main_node.grid.invalidate_caches()


func _run(frames: int) -> void:
	for i in frames:
		main_node._process(0.05)
		await process_frame


func _init() -> void:
	main_node = load("res://scenes/game.tscn").instantiate()
	root.add_child(main_node)
	await process_frame
	await process_frame
	main_node.mole_arrival_remaining = 1.0e9
	main_node.mole_spawned = true
	main_node.goblin_spawned = true
	main_node.halfling_spawned = true
	main_node.halfling_timer_started = true
	var goblin_def: CreatureDefinition = load("res://resources/elements/creatures/goblin.tres")
	var halfling_def: CreatureDefinition = load("res://resources/elements/creatures/halfling.tres")
	var origin: Vector2i = main_node.grid.map_origin

	_reset(30)
	var goblin := _spawn(goblin_def, origin + Vector2i(10, 15))
	var halfling := _spawn(halfling_def, origin + Vector2i(14, 15))
	var start_distance := goblin.global_position.distance_to(halfling.global_position)
	await _run(10)
	_check("willing pair chases", goblin.global_position.distance_to(halfling.global_position) < start_distance)

	_reset(30)
	goblin = _spawn(goblin_def, origin + Vector2i(10, 15))
	halfling = _spawn(halfling_def, origin + Vector2i(14, 15))
	goblin.current_health = 2.0
	var flee_decision: CreatureBrain.Decision = main_node.brain.decide(goblin, 0.05)
	_check("wounded goblin chooses to flee", flee_decision.action == CreatureBrain.Action.FLEE)

	_reset(30)
	goblin = _spawn(goblin_def, origin + Vector2i(10, 15))
	goblin.stats.aggression = 0.2
	halfling = _spawn(halfling_def, origin + Vector2i(13, 15))
	halfling.stats.max_health = 60.0
	halfling.current_health = 60.0
	halfling.stats.run_speed = 40.0
	halfling.movement_speed = 40.0
	start_distance = goblin.global_position.distance_to(halfling.global_position)
	await _run(20)
	_check("unwilling goblin avoids a much stronger enemy", goblin.global_position.distance_to(halfling.global_position) > start_distance + 20.0)

	_reset(30)
	goblin = _spawn(goblin_def, origin + Vector2i(10, 15))
	var start := goblin.global_position
	await _run(200)
	_check("idle goblin wanders", goblin.global_position.distance_to(start) > 5.0)

	_reset(30)
	halfling = _spawn(halfling_def, origin + Vector2i(10, 15))
	goblin = _spawn(goblin_def, origin + Vector2i(12, 15))
	var detected: Array[CreatureToken] = main_node._detect_enemies(halfling)
	var decision: CreatureBrain.Decision = main_node.brain.decide(halfling, 0.05)
	_check("halfling in reach attacks goblin", decision.action == CreatureBrain.Action.ATTACK or decision.action == CreatureBrain.Action.CHASE)
	_check("detects the goblin", detected.has(goblin))

	_reset(30)
	goblin = _spawn(goblin_def, origin + Vector2i(10, 15))
	var click_position: Vector2 = main_node.get_viewport().canvas_transform * goblin.global_position
	main_node._handle_left_click(click_position)
	_check("single click selects and tracks a Denizen", main_node.selected_creature == goblin and main_node.tracked_creature == goblin)
	main_node._handle_left_click(click_position)
	_check("clicking selected Denizen again deselects", main_node.selected_creature == null and main_node.tracked_creature == null)
	main_node._select_creature(goblin)
	var escape := InputEventKey.new()
	escape.keycode = KEY_ESCAPE
	escape.pressed = true
	main_node._input(escape)
	_check("Escape deselects and stops tracking", main_node.selected_creature == null and main_node.tracked_creature == null)

	_reset(30)
	main_node.dig_orders.clear()
	main_node.active_dig_cell = NavigationGrid.NO_CELL
	main_node.dig_progress = 0.0
	main_node.dig_assignment_pending = false
	main_node.dig_candidate_retry = false
	main_node.dig_assignment_failed = false
	main_node.pending_dig_candidates.clear()
	main_node.manual_move_active = false
	main_node.manual_route_pending = false
	main_node.move_into_dug_cell = false
	main_node.navigator.cancel_route_request(main_node.mole_token)
	var approach_cell := origin + Vector2i(15, 15)
	var rock_cell := approach_cell + Vector2i.RIGHT
	main_node._set_tile_type(rock_cell, "rock")
	main_node.mole_token.initialize(main_node.mole_definition, approach_cell, main_node.PIXELS_PER_METER)
	main_node.mole_token.global_position = main_node.grid.cell_to_screen(approach_cell)
	main_node.mole_token.cell = approach_cell
	main_node.mole_token.visible = true
	main_node.mole_present = true
	main_node.mole_token.is_exiting_gate = false
	main_node.mole_token.gate_exit_start_cell = NavigationGrid.NO_CELL
	main_node.dig_orders.append(rock_cell)
	main_node._assign_next_dig()
	for i in 100:
		main_node._process(0.05)
		if main_node.active_dig_cell != NavigationGrid.NO_CELL:
			break
	var dig_target: Vector2 = main_node.mole_token.waypoints[-1]
	_check("Mole approaches rock inside adjacent tile", main_node.grid.screen_to_cell(dig_target) == approach_cell)
	_check(
		"Mole stops close to rock face",
		dig_target.distance_to(main_node.grid.cell_to_screen(approach_cell)) >= 10.0
		and dig_target.distance_to(main_node.grid.cell_to_screen(approach_cell)) <= 13.0
	)
	for i in 6:
		main_node._process_mole(0.05)
	_check("Mole plays bite animation while digging", main_node.mole_token.is_digging and main_node.mole_token.dig_animation_time > 0.0)

	print("failures=", failures)
	quit(failures)
