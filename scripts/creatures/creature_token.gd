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


func initialize(creature_definition: CreatureDefinition, start_cell: Vector2i, pixels_per_meter: float) -> void:
	definition = creature_definition
	stats = definition.stats.duplicate(true) as CreatureStats
	var sprite := get_node_or_null("Sprite2D") as Sprite2D
	if sprite == null:
		sprite = Sprite2D.new()
		sprite.name = "Sprite2D"
		add_child(sprite)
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
