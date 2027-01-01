extends SceneTree
# Regression check for manually ordering the Magic Mole to open ground.
# Run: godot --headless --path . --script tests/navigation/mole_move_check.gd


func _init() -> void:
	var main_node: Node = load("res://scenes/game.tscn").instantiate()
	root.add_child(main_node)
	await process_frame
	await process_frame

	var grid: NavigationGrid = main_node.grid
	var origin: Vector2i = grid.map_origin
	var size := 30
	main_node.cells.clear()
	for y in size:
		for x in size:
			var cell := origin + Vector2i(x, y)
			var edge := x == 0 or y == 0 or x == size - 1 or y == size - 1
			main_node.cells[cell] = "rock" if edge else "open"
	grid.configure_map(origin, size, size)
	main_node.gate_objects.clear()
	grid.invalidate_caches()

	var start := origin + Vector2i(10, 15)
	var destination := origin + Vector2i(17, 15)
	main_node.mole_token.initialize(main_node.mole_definition, start, main_node.PIXELS_PER_METER)
	main_node.mole_token.global_position = grid.cell_to_screen(start)
	main_node.mole_token.cell = start
	main_node.mole_token.visible = true
	main_node.mole_present = true
	main_node.mole_spawned = true
	main_node.navigator.rebuild_creature_index()
	main_node._move_mole_to(destination, grid.cell_to_screen(destination))
	if not main_node.manual_route_pending:
		quit(1)
		return

	var initial_position: Vector2 = main_node.mole_token.global_position
	for i in 100:
		main_node._process(0.05)
	var distance_moved: float = initial_position.distance_to(main_node.mole_token.global_position)
	print("Mole queued route moved=", distance_moved, " status=", main_node.status_text)
	quit(0 if distance_moved > 100.0 else 1)
