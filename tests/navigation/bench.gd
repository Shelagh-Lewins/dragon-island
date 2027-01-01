extends SceneTree
# Navigation benchmark / stress harness.
# Run: godot --headless --path . --script tests/navigation/bench.gd -- SIZE CREATURES SEED [dynamic]
# Reports terrain hits, creature overlaps, stalls, frame times and planning times.

var main_node


func _spawn(definition: CreatureDefinition, position: Vector2) -> CreatureToken:
	var cell: Vector2i = main_node.grid.screen_to_cell(position)
	var token: CreatureToken = definition.scene.instantiate()
	token.initialize(definition, cell, main_node.PIXELS_PER_METER)
	main_node.get_node("Level/Creatures").add_child(token)
	token.global_position = position
	token.cell = cell
	token.visible = true
	main_node.creature_tokens.append(token)
	return token


func _build_map(size: int, open_cells: Array) -> void:
	var origin: Vector2i = main_node.grid.map_origin
	main_node.cells.clear()
	for y in size:
		for x in size:
			var cell := origin + Vector2i(x, y)
			var edge := x == 0 or y == 0 or x == size - 1 or y == size - 1
			var rock := edge or randf() < 0.12
			# Walls with gaps, so the map has rooms and chokepoints.
			if not edge and (x % 20 == 0 or y % 20 == 0) and (x + y) % 7 != 0:
				rock = true
			main_node.cells[cell] = "rock" if rock else "open"
			if not rock:
				open_cells.append(cell)
	main_node.grid.configure_map(origin, size, size)
	main_node.gate_objects.clear()
	main_node.grid.invalidate_caches()


func _init() -> void:
	var args := OS.get_cmdline_user_args()
	var size := int(args[0])
	var count := int(args[1])
	var seed_value := int(args[2])
	var dynamic := args.size() > 3 and args[3] == "dynamic"
	var frame_count := int(args[4]) if args.size() > 4 else 1800
	var t_start := Time.get_ticks_msec()
	main_node = load("res://scenes/game.tscn").instantiate()
	root.add_child(main_node)
	await process_frame
	await process_frame
	seed(seed_value)
	var open_cells: Array = []
	_build_map(size, open_cells)
	print("map built ms=", Time.get_ticks_msec() - t_start)
	main_node.mole_arrival_remaining = 0.0
	main_node.goblin_spawned = true
	main_node.halfling_spawned = true
	main_node.halfling_timer_started = true
	var tokens: Array[CreatureToken] = []
	var tries := 0
	while tokens.size() < count and tries < count * 20:
		tries += 1
		var cell: Vector2i = open_cells[randi() % open_cells.size()]
		var position: Vector2 = main_node.grid.cell_to_screen(cell) + Vector2(
			randf_range(-12.0, 12.0), randf_range(-6.0, 6.0)
		)
		var definition: CreatureDefinition = (
			main_node.goblin_definition if tokens.size() % 2 == 0 else main_node.halfling_definition
		)
		var probe: CreatureToken = definition.scene.instantiate()
		probe.initialize(definition, cell, main_node.PIXELS_PER_METER)
		var fits: bool = (
			main_node.navigator.can_traverse_position(probe, position)
			and main_node.navigator.has_room_for_creature(probe, position)
		)
		probe.free()
		if fits:
			tokens.append(_spawn(definition, position))
	print("spawned ms=", Time.get_ticks_msec() - t_start)
	var terrain_hits := 0
	var overlap_hits := 0
	var stalls := 0
	var frame_times: Array[float] = []
	var order_times: Array[float] = []
	var last_position := {}
	var stall_time := {}
	for token in tokens:
		last_position[token] = token.global_position
		stall_time[token] = 0.0
	for frame in frame_count:
		if frame % 60 == 0:
			print("frame ", frame, " ms=", Time.get_ticks_msec() - t_start)
		if frame % 60 == 0:
			for token in tokens:
				if randf() < 0.5:
					continue
				var target: Vector2i = open_cells[randi() % open_cells.size()]
				var started := Time.get_ticks_usec()
				main_node._move_combat_creature_to(
					token, target, main_node.grid.cell_to_screen(target)
				)
				order_times.append((Time.get_ticks_usec() - started) / 1000.0)
		if dynamic and frame % 30 == 15:
			var flip: Vector2i = open_cells[randi() % open_cells.size()]
			var occupied := false
			for token in tokens:
				if token.global_position.distance_to(main_node.grid.cell_to_screen(flip)) < 60.0:
					occupied = true
			if not occupied:
				main_node._set_tile_type(flip, "rock" if main_node.cells[flip] == "open" else "open")
		var frame_start := Time.get_ticks_usec()
		main_node._process(0.05)
		frame_times.append((Time.get_ticks_usec() - frame_start) / 1000.0)
		if frame_times[-1] > 30.0:
			print("spike frame=", frame, " ms=", frame_times[-1])
		if frame % 5 == 0:
			for i in tokens.size():
				var a := tokens[i]
				if not main_node.grid.has_terrain_clearance(
					a.global_position, a.physical_radius_pixels, a.gate_exit_start_cell
				):
					terrain_hits += 1
				for j in range(i + 1, tokens.size()):
					var b := tokens[j]
					var limit := a.physical_radius_pixels + b.physical_radius_pixels - 0.5
					if a.global_position.distance_squared_to(b.global_position) < limit * limit:
						overlap_hits += 1
		for token in tokens:
			if not token.waypoints.is_empty() and token.global_position.distance_to(last_position[token]) < 0.3:
				stall_time[token] += 0.05
				if stall_time[token] >= 2.0:
					stalls += 1
					stall_time[token] = -1000.0
			elif stall_time[token] > -500.0:
				stall_time[token] = 0.0
			last_position[token] = token.global_position
	var vision_start := Time.get_ticks_usec()
	main_node._update_vision()
	print("single _update_vision ms=%.1f" % ((Time.get_ticks_usec() - vision_start) / 1000.0))
	frame_times.sort()
	order_times.sort()
	var average := 0.0
	for value in frame_times:
		average += value
	average /= frame_times.size()
	print(
		"size=%d creatures=%d seed=%d dynamic=%s terrain_hits=%d overlap_hits=%d stalls=%d" % [
			size, tokens.size(), seed_value, dynamic, terrain_hits, overlap_hits, stalls
		]
	)
	print(
		"frame_ms avg=%.2f p95=%.2f max=%.2f | order_ms p50=%.2f p95=%.2f max=%.2f (n=%d)" % [
			average,
			frame_times[int(frame_times.size() * 0.95)],
			frame_times[-1],
			order_times[int(order_times.size() * 0.5)],
			order_times[int(order_times.size() * 0.95)],
			order_times[-1],
			order_times.size(),
		]
	)
	quit()
