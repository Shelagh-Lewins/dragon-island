class_name CreatureToken
extends Node2D

const DEATH_ANIMATION_SECONDS := 5.0
const BODY_FADE_START_SECONDS := 1.8
const SPIRIT_ANIMATION_SECONDS := 4.5
const SPIRIT_RISE_SIZES := 5.0

# A need icon appears over the head once the worst need reaches this level.
const NEED_ICON_THRESHOLD := 0.5

# Health, food or energy at or below this fraction is shown as a flashing warning.
const CRITICAL_FRACTION := 0.1
const FLASH_PERIOD_SECONDS := 0.8

enum NeedIcon { NONE, HUNGRY, TIRED }

var is_selected := false
var need_icon := NeedIcon.NONE
var definition: CreatureDefinition
var stats: CreatureStats
var current_health := 0.0
var physical_radius_pixels := 0.0
var cell := Vector2i.ZERO
var attack_cooldown_remaining := 0.0
var combat_target_id := 0
var combat_target_cell := Vector2i(-1, -1)
var last_known_route_cell := Vector2i(-1, -1)
var target_memory_remaining := 0.0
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
var death_animation_active := false
var death_animation_elapsed := 0.0
var manual_order_active := false
var behaviour_action := CreatureBrain.Action.IDLE
var behaviour_timer := 0.0
var idle_behavior_initialized := false
var idle_state_remaining := 0.0
var idle_wandering := false
var movement_speed := 0.0
# Need levels run from 0 (satisfied) to 1 (critical).
var hunger := 0.0
var fatigue := 0.0
var experience_level := 1
var food_target_id := 0
# Resting: rest_active from deciding to rest until restored; is_sleeping once in the lair.
var rest_active := false
var is_sleeping := false
var lair: LairObject
var lair_build_cell := Vector2i(-1, -1)
var lair_retry_remaining := 0.0
var food_retry_remaining := 0.0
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
	sprite.modulate = Color.WHITE
	current_health = stats.max_health
	cell = start_cell
	combat_target_id = 0
	combat_target_cell = Vector2i(-1, -1)
	last_known_route_cell = Vector2i(-1, -1)
	target_memory_remaining = 0.0
	movement_direction = Vector2.ZERO
	steer_sign = 0
	stuck_seconds = 0.0
	replan_count = 0
	is_moving = false
	is_exiting_gate = false
	gate_exit_start_cell = Vector2i(-1, -1)
	is_dead = false
	death_animation_active = false
	death_animation_elapsed = 0.0
	behaviour_action = CreatureBrain.Action.IDLE
	behaviour_timer = 0.0
	idle_behavior_initialized = false
	idle_state_remaining = 0.0
	idle_wandering = false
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
		death_animation_active = true
		death_animation_elapsed = 0.0
		is_moving = false
		is_digging = false
		var sprite := get_node_or_null("Sprite2D") as Sprite2D
		if sprite != null:
			sprite.position = Vector2.ZERO
			sprite.rotation = 0.0
			sprite.modulate = Color("90969c")
		queue_redraw()
		return true
	queue_redraw()
	return false


func advance_needs(time_step: float, exertion := 1.0) -> void:
	if is_dead or time_step <= 0.0:
		return
	if is_sleeping:
		var rate := 0.5 if needs_both_rests() else 1.0
		fatigue = maxf(0.0, fatigue - rate * time_step / stats.sleep_seconds_to_recover)
		current_health = minf(
			stats.max_health,
			current_health + rate * stats.rest_health_per_second * stats.max_health * time_step
		)
	else:
		hunger = minf(1.0, hunger + exertion * time_step / stats.hunger_seconds_to_critical)
		fatigue = minf(1.0, fatigue + exertion * time_step / stats.fatigue_seconds_to_critical)
	refresh_need_icon()


func needs_energy_rest() -> bool:
	return 1.0 - fatigue < stats.rest_energy_threshold


func needs_health_rest() -> bool:
	return current_health < stats.max_health * stats.rest_health_threshold


# Injured and tired at once recovers at half rate.
func needs_both_rests() -> bool:
	return needs_energy_rest() and needs_health_rest()


func is_fully_rested() -> bool:
	return fatigue <= 0.02 and current_health >= stats.max_health * 0.98


func is_health_critical() -> bool:
	return current_health <= stats.max_health * CRITICAL_FRACTION


func is_need_critical() -> bool:
	return maxf(hunger, fatigue) >= 1.0 - CRITICAL_FRACTION


# True for half of each flash period; shared so every warning blinks together.
static func flash_on() -> bool:
	return fmod(Time.get_ticks_msec() / 1000.0, FLASH_PERIOD_SECONDS) < FLASH_PERIOD_SECONDS * 0.5


func refresh_need_icon() -> void:
	var icon := NeedIcon.NONE
	if is_sleeping:
		icon = NeedIcon.TIRED
	else:
		# The tired icon appears exactly when the creature decides to go and rest.
		var is_tired := (
			needs_energy_rest() if stats.lair_type != &"" else fatigue >= NEED_ICON_THRESHOLD
		)
		var is_hungry := hunger >= NEED_ICON_THRESHOLD
		if is_tired and (not is_hungry or fatigue > hunger):
			icon = NeedIcon.TIRED
		elif is_hungry:
			icon = NeedIcon.HUNGRY
	if icon != need_icon:
		need_icon = icon
		queue_redraw()


func advance_death_animation(time_step: float) -> void:
	if not death_animation_active or time_step <= 0.0:
		return
	death_animation_elapsed += time_step
	var sprite := get_node_or_null("Sprite2D") as Sprite2D
	if death_animation_elapsed >= DEATH_ANIMATION_SECONDS:
		death_animation_active = false
		visible = false
		if sprite != null:
			sprite.modulate = Color.WHITE
		queue_redraw()
		return
	if sprite != null and death_animation_elapsed > BODY_FADE_START_SECONDS:
		var fade_duration := 3.0 - BODY_FADE_START_SECONDS
		var fade_progress := clampf((death_animation_elapsed - BODY_FADE_START_SECONDS) / fade_duration, 0.0, 1.0)
		sprite.modulate = Color(0.56, 0.59, 0.62, 1.0 - fade_progress)
	queue_redraw()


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
	if death_animation_active:
		_draw_death_spirit()
		return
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
		var bar_color := Color("75ed72")
		if is_health_critical():
			bar_color = Color("ff3b30") if flash_on() else Color("8f1d18")
		draw_rect(Rect2(-bar_width * 0.5 + 1.0, bar_top + 1.0, (bar_width - 2.0) * health_ratio, 3), bar_color)
	if need_icon != NeedIcon.NONE:
		_draw_need_icon()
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


func _draw_need_icon() -> void:
	var anchor := Vector2(0.0, -physical_radius_pixels - 18.0)
	var critical := is_need_critical() and not is_sleeping
	if critical and flash_on():
		draw_circle(anchor + Vector2(0.0, 1.0), 9.0, Color(1.0, 0.15, 0.1, 0.55))
	if need_icon == NeedIcon.TIRED:
		var font := ThemeDB.fallback_font
		var zzz_color := Color("ff5a4f") if critical else Color("bfd7ff")
		draw_string(font, anchor + Vector2(-8.0, 4.0), "Zzz", HORIZONTAL_ALIGNMENT_LEFT, -1, 12, zzz_color)
		return
	var cap := PackedVector2Array()
	for step in range(9):
		var angle := PI + PI * step / 8.0
		cap.append(anchor + Vector2(cos(angle) * 6.0, sin(angle) * 5.0))
	draw_rect(Rect2(anchor + Vector2(-2.0, -0.5), Vector2(4.0, 6.0)), Color("f3e9d2"))
	draw_colored_polygon(cap, Color("d9534f"))
	draw_circle(anchor + Vector2(-2.5, -2.5), 1.0, Color("ffffff"))
	draw_circle(anchor + Vector2(2.5, -2.0), 1.0, Color("ffffff"))


func _draw_death_spirit() -> void:
	if death_animation_elapsed >= SPIRIT_ANIMATION_SECONDS:
		return
	var progress := clampf(death_animation_elapsed / SPIRIT_ANIMATION_SECONDS, 0.0, 1.0)
	var spirit_size := maxf(6.0, physical_radius_pixels * 1.3)
	var spirit_center := Vector2(
		0.0,
		-physical_radius_pixels - spirit_size - 3.0 - spirit_size * SPIRIT_RISE_SIZES * progress
	)
	var spirit_points := PackedVector2Array(
		[
			spirit_center + Vector2(-0.5, -0.2) * spirit_size,
			spirit_center + Vector2(-0.45, -0.65) * spirit_size,
			spirit_center + Vector2(-0.25, -0.95) * spirit_size,
			spirit_center + Vector2(0.25, -0.95) * spirit_size,
			spirit_center + Vector2(0.45, -0.65) * spirit_size,
			spirit_center + Vector2(0.5, -0.2) * spirit_size,
			spirit_center + Vector2(0.5, 0.55) * spirit_size,
			spirit_center + Vector2(0.2, 0.35) * spirit_size,
			spirit_center + Vector2(0.0, 0.6) * spirit_size,
			spirit_center + Vector2(-0.2, 0.35) * spirit_size,
			spirit_center + Vector2(-0.5, 0.55) * spirit_size,
		]
	)
	var opacity := 1.0 - progress
	draw_colored_polygon(spirit_points, Color(0.86, 0.94, 1.0, opacity))
	var eye_color := Color(0.25, 0.34, 0.43, opacity)
	draw_circle(spirit_center + Vector2(-0.18, -0.1) * spirit_size, spirit_size * 0.06, eye_color)
	draw_circle(spirit_center + Vector2(0.18, -0.1) * spirit_size, spirit_size * 0.06, eye_color)
