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
	for lair: LairObject in main_node.lair_objects:
		lair.free()
	main_node.lair_objects.clear()
	main_node.grid.invalidate_caches()
	# Keep random spontaneous mushrooms out of the other checks.
	main_node.spontaneous_food_enabled = false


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
	var idle_mole_cell := origin + Vector2i(15, 15)
	main_node.mole_token.initialize(main_node.mole_definition, idle_mole_cell, main_node.PIXELS_PER_METER)
	main_node.mole_token.global_position = main_node.grid.cell_to_screen(idle_mole_cell)
	main_node.mole_token.visible = true
	main_node.mole_token.is_exiting_gate = false
	main_node.mole_token.waypoints.clear()
	main_node.mole_token.stats.idle_time_min_seconds = 2.5
	main_node.mole_token.stats.idle_time_max_seconds = 2.5
	main_node.mole_token.stats.wander_time_min_seconds = 1.5
	main_node.mole_token.stats.wander_time_max_seconds = 1.5
	main_node.mole_present = true
	main_node.mole_spawned = true
	main_node.brain.reset_idle_behavior(main_node.mole_token)
	main_node.dig_orders.clear()
	main_node.manual_move_active = false
	main_node.manual_route_pending = false
	main_node.navigator.rebuild_creature_index()
	var mole_start: Vector2 = main_node.mole_token.global_position
	await _run(10)
	_check(
		"idle Mole waits before moving",
		main_node.mole_token.global_position.distance_to(mole_start) < 1.0
	)
	var mole_wander_started := false
	for frame in 80:
		await _run(1)
		if main_node.mole_token.idle_wandering:
			mole_wander_started = true
			break
	_check("idle Mole starts wandering after its pause", mole_wander_started)
	var mole_wander_start: Vector2 = main_node.mole_token.global_position
	var mole_wander_finished := false
	var mole_wander_frames := 0
	for frame in 60:
		await _run(1)
		mole_wander_frames += 1
		if not main_node.mole_token.idle_wandering:
			mole_wander_finished = true
			break
	_check(
		"idle Mole walks for its configured wander time",
		mole_wander_finished
		and mole_wander_frames <= 40
		and main_node.mole_token.global_position.distance_to(mole_wander_start) > 1.0
	)
	var mole_pause_position: Vector2 = main_node.mole_token.global_position
	await _run(10)
	_check(
		"idle Mole pauses between walks",
		main_node.mole_token.global_position.distance_to(mole_pause_position) < 1.0
	)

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
	main_node._select_creature(goblin)
	var panel_rect: Rect2 = main_node._creature_panel_rect(main_node.get_viewport_rect().size)
	goblin.manual_order_active = false
	main_node._handle_left_click(panel_rect.get_center())
	_check("clicking the stats panel keeps the selection and issues no order", main_node.selected_creature == goblin and not goblin.manual_order_active and goblin.waypoints.is_empty())
	main_node._deselect_creature()

	_reset(30)
	goblin = _spawn(goblin_def, origin + Vector2i(10, 15))
	var goblin_sprite := goblin.get_node("Sprite2D") as Sprite2D
	var defeated := goblin.receive_damage(goblin.current_health)
	_check("defeat starts a death animation", defeated and goblin.is_dead and goblin.death_animation_active)
	_check("defeated creature is greyed out", goblin_sprite.modulate.r < 0.7 and goblin_sprite.modulate.a == 1.0)
	main_node._sync_creature_layer()
	_check("dead creature stays visible during its death animation", goblin.visible)
	main_node.game_outcome = "The Adventurers win."
	main_node._process(1.9)
	_check("death animation remains active while the spirit rises", goblin.death_animation_active and goblin.visible)
	_check("character fades after the spirit", goblin_sprite.modulate.a < 1.0)
	main_node._process(3.2)
	_check("death animation hides the creature after the spirit has risen", not goblin.death_animation_active and not goblin.visible)
	main_node.game_outcome = ""

	_reset(30)
	var mole_cell := origin + Vector2i(10, 15)
	main_node.mole_token.initialize(main_node.mole_definition, mole_cell, main_node.PIXELS_PER_METER)
	main_node.mole_token.global_position = main_node.grid.cell_to_screen(mole_cell)
	main_node.mole_token.cell = mole_cell
	main_node.mole_token.visible = true
	main_node.mole_spawned = true
	main_node.mole_present = true
	var queued_rock := mole_cell + Vector2i(0, 1)
	main_node._set_tile_type(queued_rock, "rock")
	main_node.dig_orders.clear()
	main_node.dig_orders.append(queued_rock)
	main_node.active_dig_cell = queued_rock
	main_node.dig_progress = 0.2
	main_node.manual_move_active = false
	main_node.manual_route_pending = false
	main_node.dig_assignment_pending = false
	main_node.move_into_dug_cell = false
	halfling = _spawn(halfling_def, mole_cell + Vector2i(2, 0))
	main_node._process_mole(0.05)
	_check("healthy Mole does not flee", main_node.mole_token.behaviour_action != CreatureBrain.Action.FLEE)
	main_node.mole_token.receive_damage(1.0)
	main_node._process_mole(0.05)
	_check(
		"injured Mole flees a visible enemy",
		main_node.mole_token.behaviour_action == CreatureBrain.Action.FLEE
		and main_node.navigator.has_route_request(main_node.mole_token)
	)
	_check(
		"fleeing interrupts active digging but preserves the player order",
		main_node.active_dig_cell == NavigationGrid.NO_CELL
		and main_node.dig_orders.has(queued_rock)
	)
	main_node.navigator.cancel_route_request(main_node.mole_token)

	_reset(30)
	main_node.mole_present = false
	main_node.mole_spawned = false
	var adventurer_gate_cell := origin + Vector2i(15, 15)
	var adventurer_gate := GateObject.new()
	adventurer_gate.definition = load("res://resources/elements/objects/adventurer_gate.tres")
	main_node.gate_objects[adventurer_gate_cell] = adventurer_gate
	main_node._update_vision()
	_check("Adventurer Gate does not reveal terrain to the player", main_node.visible_cells.is_empty())
	main_node.gate_objects.clear()
	adventurer_gate.free()
	var vision_source := origin + Vector2i(15, 15)
	var corner_wall_x := vision_source + Vector2i.RIGHT
	var corner_wall_y := vision_source + Vector2i.DOWN
	var behind_corner := vision_source + Vector2i(1, 1)
	main_node._set_tile_type(corner_wall_x, "rock")
	main_node._set_tile_type(corner_wall_y, "rock")
	main_node.visible_cells.clear()
	main_node._reveal_vision_from(vision_source, 2)
	_check("opaque rock at the visible edge remains visible", main_node.visible_cells.has(corner_wall_x))
	_check("vision cannot pass diagonally between opaque corner tiles", not main_node.visible_cells.has(behind_corner))
	var goblin_cell := origin + Vector2i(10, 15)
	var halfling_cell := origin + Vector2i(13, 15)
	goblin = _spawn(goblin_def, goblin_cell)
	halfling = _spawn(halfling_def, halfling_cell)
	main_node._process_combat_creatures(0.05)
	_check("Goblin begins pursuing the visible Halfling", goblin.behaviour_action == CreatureBrain.Action.CHASE)
	halfling.cell = halfling_cell + Vector2i.LEFT
	halfling.global_position = main_node.grid.cell_to_screen(halfling.cell)
	main_node.navigator.rebuild_creature_index()
	main_node._process_combat_creatures(0.05)
	_check("Goblin updates its pursuit when the Halfling moves", goblin.combat_target_cell == halfling.cell)
	halfling_cell = halfling.cell
	main_node._set_tile_type(origin + Vector2i(11, 15), "rock")
	halfling.cell = halfling_cell + Vector2i.RIGHT
	halfling.global_position = main_node.grid.cell_to_screen(halfling.cell)
	halfling.visible = true
	main_node.visible_cells[halfling.cell] = true
	main_node.navigator.rebuild_creature_index()
	_check("player can still see the Halfling beyond the corner", halfling.visible)
	_check("Goblin's line of sight is blocked by the corner", main_node._detect_enemies(goblin).is_empty())
	main_node._process_combat_creatures(0.05)
	_check(
		"Goblin pursues the Halfling's last-seen tile around the corner",
		goblin.behaviour_action == CreatureBrain.Action.CHASE
		and goblin.last_known_route_cell == halfling_cell
		and main_node.navigator.has_route_request(goblin)
	)
	main_node.navigator.cancel_route_request(goblin)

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
	main_node.mole_spawned = true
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

	_reset(30)
	main_node.mole_present = false
	main_node.mole_spawned = false
	main_node.gate_objects.clear()
	var spawn_gate_cell := origin + Vector2i(15, 15)
	var spawn_gate := GateObject.new()
	spawn_gate.definition = load("res://resources/elements/objects/adventurer_gate.tres")
	main_node.gate_objects[spawn_gate_cell] = spawn_gate
	main_node._update_vision()
	for x in range(-1, 2):
		for y in range(-1, 2):
			main_node.visible_cells[spawn_gate_cell + Vector2i(x, y)] = true
	main_node.halfling_timer_started = true
	var spawned: bool = main_node._try_spawn_creature_from_gate(halfling_def)
	var emerging: CreatureToken = main_node.creature_tokens[-1]
	var exit_target: Vector2 = emerging.waypoints[-1]
	emerging.visible = false
	for i in 100:
		main_node._process_combat_creatures(0.05)
	_check(
		"spawned creature leaves the Gate even when the player cannot see it",
		spawned and not emerging.is_exiting_gate and emerging.global_position.distance_to(exit_target) < 12.0
	)

	_reset(30)
	main_node.mole_present = false
	main_node.mole_spawned = false
	var hidden_start := origin + Vector2i(10, 15)
	goblin = _spawn(goblin_def, hidden_start)
	goblin.visible = false
	var hidden_target: Vector2 = goblin.global_position + Vector2(100.0, 0.0)
	goblin.waypoints = [hidden_target]
	goblin.movement_speed = 50.0
	main_node._advance_creature(goblin, 1.0)
	_check(
		"hidden creature covers distance at its real speed",
		absf(goblin.global_position.distance_to(hidden_target) - 50.0) < 0.1
	)
	main_node._advance_creature(goblin, 2.0)
	_check("hidden creature reaches its destination", goblin.global_position.is_equal_approx(hidden_target) and goblin.waypoints.is_empty())
	halfling = _spawn(halfling_def, hidden_start + Vector2i(3, 0))
	goblin.visible = false
	halfling.visible = false
	goblin.global_position = main_node.grid.cell_to_screen(hidden_start)
	goblin.cell = hidden_start
	main_node.navigator.rebuild_creature_index()
	main_node._process_combat_creatures(0.05)
	_check("hidden creatures still make behaviour decisions", goblin.behaviour_action == CreatureBrain.Action.CHASE)

	var needy := _spawn(goblin_def, hidden_start)
	needy.visible = false
	needy.advance_needs(needy.stats.hunger_seconds_to_critical * 0.5)
	_check("hunger rises in simulation time even while hidden", absf(needy.hunger - 0.5) < 0.001)
	needy.advance_needs(needy.stats.fatigue_seconds_to_critical * 5.0)
	_check("needs clamp at critical", needy.hunger == 1.0 and needy.fatigue == 1.0)

	_reset(30)
	main_node.navigator.pending_routes.clear()
	main_node.navigator.pending_replans.clear()
	for old_food: FoodObject in main_node.food_objects:
		old_food.free()
	main_node.food_objects.clear()
	main_node.mole_present = false
	main_node.mole_spawned = false
	var mushroom_def: FoodDefinition = load("res://resources/elements/objects/mushroom.tres")
	var pond_cell := origin + Vector2i(20, 15)
	main_node._set_tile_type(pond_cell, "water")
	_check("water is not walkable", not main_node.grid.is_walkable(pond_cell))
	var shore_food: FoodObject = main_node._spawn_food(
		mushroom_def, main_node.grid.cell_to_screen(pond_cell + Vector2i(-1, 0))
	)
	for i in 60:
		shore_food.spread_remaining = 0.0
		main_node._process_food(0.0)
	var all_near_water: bool = main_node.food_objects.size() > 1
	for food: FoodObject in main_node.food_objects:
		all_near_water = all_near_water and main_node._is_terrain_near(food.cell, &"water", mushroom_def.water_reach_cells)
	_check("mushrooms spread, and only near water", all_near_water)
	_check("mushrooms do not block movement", not main_node._object_blocks_movement(shore_food.cell))
	for food: FoodObject in main_node.food_objects:
		food.free()
	main_node.food_objects.clear()
	var dry_cell := origin + Vector2i(5, 5)
	var dry_food: FoodObject = main_node._spawn_food(mushroom_def, main_node.grid.cell_to_screen(dry_cell))
	for i in 60:
		dry_food.spread_remaining = 0.0
		main_node._process_food(0.0)
	_check("mushrooms away from water do not spread", main_node.food_objects.size() == 1)
	var eater := _spawn(goblin_def, dry_cell + Vector2i(4, 0))
	eater.hunger = 0.8
	main_node.mole_spawned = true
	main_node.game_outcome = ""
	await _run(300)
	_check(
		"hungry creature eats a mushroom",
		eater.hunger < 0.5 and main_node.food_objects.is_empty()
	)
	var fed := _spawn(goblin_def, dry_cell + Vector2i(-3, 0))
	var spare: FoodObject = main_node._spawn_food(mushroom_def, main_node.grid.cell_to_screen(dry_cell))
	fed.hunger = 0.2
	await _run(100)
	_check("creature that is not hungry leaves food alone", main_node.food_objects.has(spare))

	main_node.food_objects.erase(spare)
	spare.free()
	var mole_food_cell := dry_cell + Vector2i(0, 3)
	main_node.mole_token.initialize(main_node.mole_definition, dry_cell, main_node.PIXELS_PER_METER)
	main_node.mole_token.global_position = main_node.grid.cell_to_screen(dry_cell)
	main_node.mole_token.cell = dry_cell
	main_node.mole_token.visible = true
	main_node.mole_present = true
	main_node.mole_spawned = true
	main_node.mole_token.is_exiting_gate = false
	main_node.mole_token.hunger = 0.9
	main_node.dig_orders.clear()
	main_node.manual_move_active = false
	main_node.manual_route_pending = false
	var mole_meal: FoodObject = main_node._spawn_food(mushroom_def, main_node.grid.cell_to_screen(mole_food_cell))
	await _run(300)
	_check("hungry idle Mole eats a mushroom", main_node.mole_token.hunger < 0.6 and not main_node.food_objects.has(mole_meal))

	_reset(30)
	main_node.navigator.pending_routes.clear()
	main_node.navigator.pending_replans.clear()
	main_node.mole_present = false
	for y in range(30):
		main_node._set_tile_type(origin + Vector2i(15, y), "water")
	var swimmer := _spawn(main_node.mole_definition, origin + Vector2i(10, 15))
	var walker := _spawn(goblin_def, origin + Vector2i(10, 16))
	var far_bank: Vector2i = origin + Vector2i(20, 15)
	var swim_route: Array[Vector2] = main_node.navigator.plan_route(
		swimmer, far_bank, main_node.grid.cell_to_screen(far_bank)
	)
	var walk_route: Array[Vector2] = main_node.navigator.plan_route(
		walker, far_bank, main_node.grid.cell_to_screen(far_bank)
	)
	_check("swimmer routes across water", not swim_route.is_empty())
	_check("non-swimmer cannot cross water", walk_route.is_empty())
	var river_cell := origin + Vector2i(15, 15)
	swimmer.global_position = main_node.grid.cell_to_screen(river_cell)
	_check(
		"water slows a swimmer",
		is_equal_approx(main_node.navigator.terrain_speed_multiplier(swimmer), swimmer.stats.water_speed_multiplier)
	)
	swimmer.visible = false
	swimmer.waypoints = [swimmer.global_position + Vector2(100, 0)]
	var before := swimmer.global_position
	main_node._advance_hidden_creature(swimmer, 0.1)
	var expected := swimmer.movement_speed * 0.1 * swimmer.stats.water_speed_multiplier
	_check("hidden swimmer is slowed in water", is_equal_approx(before.distance_to(swimmer.global_position), expected))

	_reset(30)
	var eye := origin + Vector2i(10, 10)
	main_node._set_tile_type(eye + Vector2i(1, 0), "rock")
	main_node.visible_cells.clear()
	main_node._reveal_vision_from(eye)
	_check("one solid corner does not hide a diagonal tile", main_node.visible_cells.has(eye + Vector2i(1, 1)))
	main_node._set_tile_type(eye + Vector2i(0, 1), "rock")
	main_node.visible_cells.clear()
	main_node._reveal_vision_from(eye)
	_check("diagonal squeezed between two rocks is hidden", not main_node.visible_cells.has(eye + Vector2i(1, 1)))
	main_node._set_tile_type(eye + Vector2i(3, 3), "rock")
	main_node._set_tile_type(eye + Vector2i(-3, -3), "open")
	main_node.visible_cells.clear()
	main_node._reveal_vision_from(eye)
	_check("rock face beside a seen open tile is visible", main_node.visible_cells.has(eye + Vector2i(1, 0)))

	_reset(30)
	main_node.mole_present = true
	var bank := origin + Vector2i(10, 10)
	main_node._set_tile_type(bank, "water")
	main_node.mole_token.global_position = main_node.grid.cell_to_screen(bank)
	_check("Mole cannot dig from water by default", not main_node._can_dig_from(bank))
	_check("Mole can still melee in water", main_node._can_perform(main_node.mole_token, CreatureAction.MELEE))
	_check("dig is not allowed in water by default", not main_node._can_perform(main_node.mole_token, CreatureAction.DIG))
	main_node.mole_token.stats.actions_allowed_in_water.append(CreatureAction.DIG)
	_check("configured creature can dig from water", main_node._can_dig_from(bank) and main_node._can_perform(main_node.mole_token, CreatureAction.DIG))
	main_node.mole_token.stats.actions_allowed_in_water.erase(CreatureAction.DIG)
	main_node.mole_token.stats.actions_allowed_in_water.erase(CreatureAction.MELEE)
	_check("melee can be disallowed in water", not main_node._can_perform(main_node.mole_token, CreatureAction.MELEE))

	_reset(30)
	for old: FoodObject in main_node.food_objects:
		old.free()
	main_node.food_objects.clear()
	var spont_def: FoodDefinition = load("res://resources/elements/objects/mushroom.tres")
	var spont_pond := origin + Vector2i(15, 15)
	main_node._set_tile_type(spont_pond, "water")
	main_node.spontaneous_food_enabled = true
	main_node._process_spontaneous_food(1.0e6)
	main_node.spontaneous_food_enabled = false
	var spont_ok: bool = main_node.food_objects.size() == 8
	for food: FoodObject in main_node.food_objects:
		var dx: int = absi(food.cell.x - spont_pond.x)
		var dy: int = absi(food.cell.y - spont_pond.y)
		spont_ok = spont_ok and maxi(dx, dy) == 1
	_check("mushrooms appear spontaneously only on the tiles adjacent to water", spont_ok)
	for food: FoodObject in main_node.food_objects:
		food.free()
	main_node.food_objects.clear()
	main_node.spontaneous_food_expected.clear()
	main_node.spontaneous_food_enabled = true
	var shore_count := 0
	for trial in 20:
		main_node._process_spontaneous_food(30.0)
		shore_count = main_node.food_objects.size()
	main_node.spontaneous_food_enabled = false
	# 8 shore tiles at one chance per 300 s each over 600 s expect about 16, capped by free tiles.
	_check("rate is per eligible tile", shore_count >= 4 and shore_count <= 8)

	_reset(30)
	main_node.mole_present = false
	var starving := _spawn(goblin_def, origin + Vector2i(5, 5))
	starving.hunger = 1.0
	var exhausted := _spawn(halfling_def, origin + Vector2i(8, 8))
	exhausted.fatigue = 1.0
	var healthy := _spawn(goblin_def, origin + Vector2i(12, 12))
	main_node._check_needs_deaths()
	_check("creature dies when food runs out", starving.is_dead)
	_check("creature dies when energy runs out", exhausted.is_dead)
	_check("creature with needs met survives", not healthy.is_dead)

	_reset(30)
	main_node.mole_present = false
	var sleeper := _spawn(goblin_def, origin + Vector2i(4, 4))
	sleeper.stats.sleep_seconds_to_recover = 5.0
	sleeper.fatigue = 0.8
	sleeper.hunger = 0.0
	main_node.navigator.pending_routes.clear()
	main_node.navigator.pending_replans.clear()
	main_node.game_outcome = ""
	main_node.mole_spawned = true
	await _run(60)
	_check("creature sleeps in the lair", sleeper.is_sleeping)
	await _run(60)
	_check("tired creature builds a lair in a corner", main_node.lair_objects.size() == 1)
	var lair_cell: Vector2i = main_node.lair_objects[0].cell if not main_node.lair_objects.is_empty() else Vector2i(-9, -9)
	_check("lair sits in a corner of open ground", lair_cell == origin + Vector2i(1, 1) or main_node._wall_neighbours(lair_cell) >= 3)
	await _run(140)
	_check("sleep restores energy and ends", sleeper.fatigue <= 0.05 and not sleeper.is_sleeping and not sleeper.rest_active)
	_check("lair is not tied to the creature", main_node.lair_objects[0].occupant == null)

	var second := _spawn(goblin_def, origin + Vector2i(5, 5))
	second.stats.sleep_seconds_to_recover = 5.0
	second.fatigue = 0.8
	main_node.navigator.pending_routes.clear()
	await _run(160)
	_check("another creature of the type reuses the free lair", main_node.lair_objects.size() == 1 and second.fatigue <= 0.05)

	second.fatigue = 0.0
	second.current_health = second.stats.max_health
	await _run(5)
	_check("lair is released when the sleeper is rested", main_node.lair_objects[0].occupant == null)
	main_node._process_lairs(main_node.lair_objects[0].definition.fade_seconds + 1.0)
	await process_frame
	_check("unoccupied lair fades away", main_node.lair_objects.is_empty())

	_reset(30)
	main_node.mole_present = false
	var hurt := _spawn(goblin_def, origin + Vector2i(4, 4))
	hurt.fatigue = 0.0
	hurt.current_health = hurt.stats.max_health * 0.4
	_check("injured creature needs rest", hurt.needs_health_rest() and not hurt.needs_energy_rest())
	hurt.is_sleeping = true
	hurt.advance_needs(10.0)
	var single_gain: float = hurt.current_health - hurt.stats.max_health * 0.4
	hurt.current_health = hurt.stats.max_health * 0.4
	hurt.fatigue = 0.9
	hurt.advance_needs(10.0)
	var double_gain: float = hurt.current_health - hurt.stats.max_health * 0.4
	_check("injured and tired recovers at half rate", absf(double_gain - single_gain * 0.5) < 0.001)

	_reset(30)
	main_node.mole_present = false
	var crowd_def: LairDefinition = load("res://resources/elements/objects/goblin_nest.tres")
	var crowd: Array[CreatureToken] = []
	for i in crowd_def.max_count + 2:
		var member := _spawn(goblin_def, origin + Vector2i(6 + i * 2, 12))
		member.fatigue = 0.8
		crowd.append(member)
	main_node.navigator.pending_routes.clear()
	await _run(400)
	_check("lair count stays under the cap", main_node.lair_objects.size() <= crowd_def.max_count)

	_reset(30)
	main_node.mole_present = false
	var worker := _spawn(goblin_def, origin + Vector2i(5, 5))
	worker.advance_needs(10.0)
	var calm_fatigue: float = worker.fatigue
	worker.fatigue = 0.0
	worker.hunger = 0.0
	worker.advance_needs(10.0, 2.0)
	_check("exertion speeds up fatigue", absf(worker.fatigue - calm_fatigue * 2.0) < 0.0001)
	worker.hunger = 0.2
	worker.is_sleeping = true
	worker.advance_needs(10.0)
	_check("hunger does not rise while asleep", worker.hunger == 0.2)
	worker.is_sleeping = false
	worker.behaviour_action = CreatureBrain.Action.ATTACK
	_check("fighting is exertion", main_node._exertion_of(worker) == worker.stats.fight_exertion)

	_reset(30)
	main_node.mole_present = false
	var icon_goblin := _spawn(goblin_def, origin + Vector2i(5, 5))
	icon_goblin.fatigue = 0.5
	icon_goblin.refresh_need_icon()
	_check("no tired icon above the rest threshold", icon_goblin.need_icon != CreatureToken.NeedIcon.TIRED)
	icon_goblin.fatigue = 0.75
	icon_goblin.refresh_need_icon()
	_check("tired icon once the creature needs rest", icon_goblin.need_icon == CreatureToken.NeedIcon.TIRED)

	_reset(30)
	main_node.mole_present = false
	var lair_def: LairDefinition = load("res://resources/elements/objects/goblin_nest.tres")
	var shown_lair: LairObject = main_node._spawn_lair(lair_def, main_node.grid.cell_to_screen(origin + Vector2i(10, 10)))
	shown_lair.visible = true
	_check("a lair can be clicked", main_node._object_at_position(shown_lair.global_position) == shown_lair)
	main_node._inspect_object(shown_lair)
	_check("inspecting a lair shows the info panel", main_node._has_info_panel() and shown_lair.inspected)
	var sleeper_state := _spawn(goblin_def, origin + Vector2i(4, 4))
	main_node._select_creature(sleeper_state)
	main_node._handle_left_click(main_node.get_viewport().canvas_transform * shown_lair.global_position)
	_check("clicking a lair with a creature selected does not inspect it", main_node.selected_creature == sleeper_state and not main_node._inspected_object_valid())
	_check("selecting a creature clears the inspected object", not main_node._inspected_object_valid() and not shown_lair.inspected)
	sleeper_state.is_sleeping = true
	_check("sleeping creature reports Sleeping", main_node._creature_state_text(sleeper_state) == "Sleeping")
	main_node._deselect_creature()

	_reset(30)
	main_node.mole_present = false
	var weary := _spawn(goblin_def, origin + Vector2i(10, 10))
	var foe := _spawn(halfling_def, origin + Vector2i(12, 10))
	main_node._update_vision()
	weary.fatigue = 0.0
	var fresh_action: int = main_node.brain.decide(weary, 0.05).action
	weary.fatigue = 0.8
	var weary_action: int = main_node.brain.decide(weary, 0.05).action
	_check("rested creature fights", fresh_action in [CreatureBrain.Action.CHASE, CreatureBrain.Action.ATTACK])
	_check("exhausted creature flees instead of fighting", weary_action == CreatureBrain.Action.FLEE)
	foe.queue_free()
	main_node.creature_tokens.erase(foe)
	main_node.navigator.rebuild_creature_index()
	weary.manual_order_active = true
	main_node.navigator.pending_routes.clear()
	await _run(2)
	_check("need for rest drops a player order", not weary.manual_order_active and weary.rest_active)

	print("failures=", failures)
	quit(failures)
