class_name CreatureDefinition
extends LevelElementDefinition

@export var scene: PackedScene
@export var faction: StringName
@export var can_dig := false
@export var stats: CreatureStats
@export var attack: AttackDefinition
@export var dig_seconds := 1.25
@export var vision_radius := 4
@export_range(1.0, 128.0, 1.0) var sprite_body_diameter_pixels := 32.0
