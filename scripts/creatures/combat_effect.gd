class_name CombatEffect
extends Node2D

var is_damage := false
var direction := Vector2.RIGHT
var age := 0.0
var duration := 0.32


func configure(damage_effect: bool, attack_direction: Vector2) -> void:
	is_damage = damage_effect
	direction = attack_direction.normalized() if attack_direction.length_squared() > 0.0 else Vector2.RIGHT


func _process(delta: float) -> void:
	age += delta
	if age >= duration:
		queue_free()
		return
	queue_redraw()


func _draw() -> void:
	var fade := 1.0 - age / duration
	var angle := direction.angle()
	if is_damage:
		var green := Color("75ed72", fade)
		var dark_green := Color("32b84c", fade)
		draw_circle(Vector2.ZERO, 14.0 * fade, Color("b7ff80", 0.35 * fade))
		for index in range(5):
			var spread := float(index) - 2.0
			var drift := Vector2(cos(angle + spread * 0.56), sin(angle + spread * 0.56))
			var distance := 8.0 + (1.0 - fade) * (14.0 + absf(spread) * 4.0)
			var drop_position := drift * distance + Vector2(0.0, -3.0 * (1.0 - fade))
			draw_circle(drop_position, (2.5 - absf(spread) * 0.25) * fade, green if index % 2 == 0 else dark_green)
			draw_line(drop_position, drop_position + drift * 3.5 * fade, dark_green, 1.8 * fade, true)
	else:
		var sweep := Color("fff1b8", fade)
		var start_angle := angle - 1.05
		var end_angle := angle + 1.05
		draw_arc(Vector2.ZERO, 19.0, start_angle, end_angle, 20, Color("d9f5e2", fade), 5.0 * fade, true)
		draw_arc(Vector2.ZERO, 24.0, start_angle + 0.12, end_angle - 0.12, 20, sweep, 2.0 * fade, true)
