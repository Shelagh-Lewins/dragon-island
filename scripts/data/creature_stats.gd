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
@export_range(1.0, 500.0, 1.0) var walk_speed := 112.0
@export_range(1.0, 700.0, 1.0) var run_speed := 168.0
@export_range(0.05, 2.0, 0.05) var physical_diameter_m := 0.25
