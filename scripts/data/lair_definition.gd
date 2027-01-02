class_name LairDefinition
extends ObjectDefinition

# Creatures whose CreatureStats.lair_type equals this id use (and build) this lair.
@export var lair_type: StringName
# Lair footprint diameter; sized to the creature that uses it.
@export_range(0.1, 2.0, 0.05) var size_m := 0.5
@export var color := Color("6b5a44")
# Simulation seconds an unoccupied lair lasts before it fades away.
@export_range(10.0, 3600.0, 10.0) var fade_seconds := 600.0
# Population cap for this lair type across the level.
@export_range(1, 50, 1) var max_count := 4
