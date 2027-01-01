class_name CreatureToken
extends Node2D

var is_selected := false
var definition: CreatureDefinition
var stats: CreatureStats
var current_health := 0.0
var cell := Vector2i.ZERO
var attack_cooldown_remaining := 0.0
var repath_remaining := 0.0
var waypoints: Array[Vector2] = []
var is_dead := false
var manual_order_active := false


func initialize(creature_definition: CreatureDefinition, start_cell: Vector2i) -> void:
	definition = creature_definition
	stats = definition.stats.duplicate(true) as CreatureStats
	var sprite := get_node_or_null("Sprite2D") as Sprite2D
	if sprite == null:
		sprite = Sprite2D.new()
		sprite.name = "Sprite2D"
		add_child(sprite)
	sprite.texture = definition.preview
	current_health = stats.max_health
	cell = start_cell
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
		draw_arc(Vector2(0, 1), 25.0, 0.0, TAU, 32, Color("ffe082"), 3.0)
	if stats != null and current_health < stats.max_health:
		var health_ratio := current_health / stats.max_health
		draw_rect(Rect2(-16, -23, 32, 5), Color("172027"))
		draw_rect(Rect2(-15, -22, 30 * health_ratio, 3), Color("75ed72"))
