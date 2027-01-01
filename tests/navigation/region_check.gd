extends SceneTree
# Checks NavigationGrid.may_be_reachable against A* on a random cave and times region building.
# Run: godot --headless --path . --script tests/navigation/region_check.gd -- SIZE PAIRS SEED


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var size := int(args[0])
	var pairs := int(args[1])
	seed(int(args[2]))
	var main_node: Node = load("res://scenes/game.tscn").instantiate()
	root.add_child(main_node)
	await process_frame
	await process_frame
	var grid: NavigationGrid = main_node.grid
	var origin: Vector2i = grid.map_origin
	var open_cells: Array[Vector2i] = []
	main_node.cells.clear()
	for y in size:
		for x in size:
			var cell := origin + Vector2i(x, y)
			var edge := x == 0 or y == 0 or x == size - 1 or y == size - 1
			var rock := edge or randf() < 0.12
			if not edge and (x % 20 == 0 or y % 20 == 0) and (x + y) % 7 != 0:
				rock = true
			main_node.cells[cell] = "rock" if rock else "open"
			if not rock:
				open_cells.append(cell)
	grid.configure_map(origin, size, size)
	main_node.gate_objects.clear()
	grid.invalidate_caches()
	for radius: float in [4.5, 9.0]:
		var started := Time.get_ticks_usec()
		grid.may_be_reachable(open_cells[0], open_cells[1], radius)
		var slices := 0
		while not grid.region_cache.has(radius):
			grid.advance_region_builds(3000)
			slices += 1
		print("radius ", radius, " regions built ms=", (Time.get_ticks_usec() - started) / 1000.0, " slices=", slices)
		var wrong := 0
		var unreachable := 0
		for i in pairs:
			var a: Vector2i = open_cells[randi() % open_cells.size()]
			var b: Vector2i = open_cells[randi() % open_cells.size()]
			var path := grid.find_path(a, b, radius, null, false)
			var reachable := a == b or not path.is_empty()
			if not reachable:
				unreachable += 1
			if grid.may_be_reachable(a, b, radius) != reachable:
				wrong += 1
		print("radius ", radius, " pairs=", pairs, " unreachable=", unreachable, " mismatches=", wrong)
	quit()
