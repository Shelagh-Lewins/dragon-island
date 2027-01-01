class_name CreatureToken
extends Node2D

var is_selected := false
var definition: CreatureDefinition
var stats: CreatureStats
var current_health := 0.0
var physical_radius_pixels := 0.0
var cell := Vector2i.ZERO
var attack_cooldown_remaining := 0.0
var combat_target_id := 0
var combat_target_cell := Vector2i(-1, -1)
var waypoints: Array[Vector2] = []
var movement_direction := Vector2.ZERO
var steer_sign := 0
var stuck_seconds := 0.0
var stuck_anchor := Vector2.ZERO
var replan_count := 0
var is_moving := false
var is_exiting_gate := false
var gate_exit_start_cell := Vector2i(-1, -1)
var is_dead := false
var manual_order_active := false
var behaviour_action := CreatureBrain.Action.IDLE
var behaviour_timer := 0.0
var movement_speed := 0.0
var is_digging := false
var dig_direction := Vector2.DOWN
var dig_animation_time := 0.0


func initialize(creature_definition: CreatureDefinition, start_cell: Vector2i, pixels_per_meter: float) -> void:
	definition = creature_definition
	stats = definition.stats.duplicate(true) as CreatureStats
	var sprite := get_node_or_null("Sprite2D") as Sprite2D
	if sprite == null:
		sprite = Sprite2D.new()
		sprite.name = "Sprite2D"
		add_child(sprite)
	sprite.rotation = 0.0
	sprite.position = Vector2.ZERO
	sprite.texture = definition.preview
	var physical_diameter_pixels := stats.physical_diameter_m * pixels_per_meter
	physical_radius_pixels = physical_diameter_pixels * 0.5
	sprite.scale = Vector2.ONE * (
		physical_diameter_pixels / definition.sprite_body_diameter_pixels
	)
	current_health = stats.max_health
	cell = start_cell
	combat_target_id = 0
	combat_target_cell = Vector2i(-1, -1)
	movement_direction = Vector2.ZERO
	steer_sign = 0
	stuck_seconds = 0.0
	replan_count = 0
	is_moving = false
	is_exiting_gate = false
	gate_exit_start_cell = Vector2i(-1, -1)
	is_dead = false
	behaviour_action = CreatureBrain.Action.IDLE
	behaviour_timer = 0.0
	movement_speed = stats.run_speed
	is_digging = false
	dig_direction = Vector2.DOWN
	dig_animation_time = 0.0


func receive_damage(amount: float) -> bool:
	if is_dead:
		return false
	current_health = maxf(0.0, current_health - amount)
	if current_health <= 0.0:
		is_dead = true
		visible = false
		return true
	queue_redraw()
	return false


func set_state(world_position: Vector2, is_visible: bool, selected: bool) -> void:
	global_position = world_position
	visible = is_visible
	is_selected = selected
	queue_redraw()


func set_dig_animation(active: bool, direction: Vector2, time_step: float) -> void:
	if not active:
		if not is_digging:
			return
		if is_digging:
			var sprite := get_node_or_null("Sprite2D") as Sprite2D
			if sprite != null:
				sprite.rotation = 0.0
				sprite.position = Vector2.ZERO
		is_digging = false
		dig_animation_time = 0.0
		queue_redraw()
		return
	is_digging = true
	if not direction.is_zero_approx():
		dig_direction = direction.normalized()
	dig_animation_time += time_step
	var sprite := get_node_or_null("Sprite2D") as Sprite2D
	if sprite != null:
		sprite.rotation = dig_direction.angle() - PI * 0.5
		var bite := maxf(0.0, sin(dig_animation_time * TAU * 3.0))
		sprite.position = dig_direction * bite
	queue_redraw()


func _draw() -> void:
	if is_selected:
		draw_arc(
			Vector2(0, 1),
			maxf(8.0, physical_radius_pixels + 6.0),
			0.0,
			TAU,
			32,
			Color("ffe082"),
			2.0
		)
	if stats != null and current_health < stats.max_health:
		var health_ratio := current_health / stats.max_health
		var bar_width := maxf(16.0, physical_radius_pixels * 4.0)
		var bar_top := -physical_radius_pixels - 8.0
		draw_rect(Rect2(-bar_width * 0.5, bar_top, bar_width, 5), Color("172027"))
		draw_rect(Rect2(-bar_width * 0.5 + 1.0, bar_top + 1.0, (bar_width - 2.0) * health_ratio, 3), Color("75ed72"))
	if is_digging:
		var bite := maxf(0.0, sin(dig_animation_time * TAU * 3.0))
		var side := Vector2(-dig_direction.y, dig_direction.x)
		var mouth := dig_direction * (physical_radius_pixels + 0.5 + bite * 1.5)
		for side_offset in [-1.0, 1.0]:
			draw_line(
				mouth + side * side_offset,
				mouth + side * side_offset + dig_direction * (1.5 + bite),
				Color("fff2c7"),
				1.2
			)
