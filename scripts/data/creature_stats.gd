class_name CreatureStats
extends Resource

@export_range(1.0, 1000.0, 1.0) var max_health := 10.0
@export_range(0.0, 100.0, 0.5) var attack_damage := 0.0
@export_range(0.0, 100.0, 0.5) var defence := 0.0
@export_range(0.0, 1.0, 0.05) var aggression := 0.5
# Flees when health falls below this fraction of maximum; 0 never flees.
@export_range(0.0, 1.0, 0.05) var self_preservation := 0.0
@export_enum("stay", "wander") var idle_behaviour := "stay"
@export_range(1, 12, 1) var wander_radius_cells := 4
@export_range(0.0, 60.0, 0.5) var idle_time_min_seconds := 2.0
@export_range(0.0, 60.0, 0.5) var idle_time_max_seconds := 3.0
@export_range(0.1, 60.0, 0.5) var wander_time_min_seconds := 1.0
@export_range(0.1, 60.0, 0.5) var wander_time_max_seconds := 2.0
# Food ids this creature eats (FoodDefinition.id), sought once hunger reaches the threshold.
@export var diet: Array[StringName] = []
@export_range(0.0, 1.0, 0.05) var hunger_seek_threshold := 0.5
@export_range(1, 30, 1) var food_search_radius_cells := 8
# Simulation seconds for a need to rise from satisfied (0) to critical (1).
@export_range(10.0, 3600.0, 10.0) var hunger_seconds_to_critical := 600.0
@export_range(10.0, 3600.0, 10.0) var fatigue_seconds_to_critical := 480.0
# Multipliers on how fast hunger and fatigue rise while digging, or while attacking, chasing
# or fleeing. 1 is ordinary activity.
@export_range(1.0, 10.0, 0.25) var dig_exertion := 2.0
@export_range(1.0, 10.0, 0.25) var fight_exertion := 2.5
# Resting: below either threshold (fraction of energy / of max health) a creature with a
# lair_type goes to a matching lair, or builds one, and sleeps there until fully restored.
@export var lair_type: StringName = &""
@export_range(0.0, 1.0, 0.05) var rest_energy_threshold := 0.3
@export_range(0.0, 1.0, 0.05) var rest_health_threshold := 0.9
@export_range(1, 30, 1) var lair_search_radius_cells := 8
# Simulation seconds of sleep to restore a full energy bar, and health restored per second
# as a fraction of max health. Both halve while the creature is injured and tired.
@export_range(5.0, 1200.0, 5.0) var sleep_seconds_to_recover := 90.0
@export_range(0.0, 0.5, 0.005) var rest_health_per_second := 0.02
# Creatures that can traverse water route through it, moving at this fraction of their
# normal speed while in it. Creatures that cannot never enter water.
@export var can_traverse_water := false
@export_range(0.1, 1.0, 0.05) var water_speed_multiplier := 0.5
# CreatureAction ids this creature can still perform while standing in water.
@export var actions_allowed_in_water: Array[StringName] = [CreatureAction.MELEE]
@export_range(1.0, 500.0, 1.0) var walk_speed := 112.0
@export_range(1.0, 700.0, 1.0) var run_speed := 168.0
@export_range(0.05, 2.0, 0.05) var physical_diameter_m := 0.25


func can_act_in_water(action: StringName) -> bool:
	return actions_allowed_in_water.has(action)
