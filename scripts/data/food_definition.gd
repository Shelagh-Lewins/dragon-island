class_name FoodDefinition
extends ObjectDefinition

# Fraction of the need bar restored when a creature eats one.
@export_range(0.0, 1.0, 0.05) var nutrition := 0.5
# Food only spreads onto open ground within water_reach_cells of this terrain id.
@export var grows_near_terrain: StringName = &"water"
@export_range(1, 6, 1) var water_reach_cells := 2
@export_range(1.0, 600.0, 1.0) var spread_seconds_min := 20.0
@export_range(1.0, 600.0, 1.0) var spread_seconds_max := 40.0
@export_range(1, 6, 1) var spread_radius_cells := 2
@export_range(2.0, 72.0, 1.0) var min_spacing_pixels := 14.0
# Average seconds between food of this type appearing by itself on each open tile
# directly beside water (every such tile rolls independently). 0 disables spontaneous growth.
@export_range(0.0, 3600.0, 10.0) var spontaneous_seconds_average := 0.0
# Population cap for this food type across the level.
@export_range(1, 200, 1) var max_count := 24
