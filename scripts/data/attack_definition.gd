class_name AttackDefinition
extends Resource

@export var id: StringName
@export var method: StringName
@export_range(0.0, 256.0, 1.0) var range_pixels := 42.0
@export_range(0.1, 10.0, 0.1) var cooldown_seconds := 1.0
