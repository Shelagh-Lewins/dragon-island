@tool
class_name GateObject
extends Node2D

@export var definition: ObjectDefinition:
	set(value):
		definition = value
		_refresh_preview()

@onready var icon: Sprite2D = $Icon


func _ready() -> void:
	_refresh_preview()
	if not Engine.is_editor_hint():
		hide()


func set_runtime_position(screen_position: Vector2) -> void:
	global_position = screen_position
	show()


func set_explored_state(is_explored: bool, is_currently_visible: bool) -> void:
	visible = is_explored
	modulate = Color.WHITE if is_currently_visible else Color(0.42, 0.48, 0.50)


func _refresh_preview() -> void:
	var sprite := get_node_or_null("Icon") as Sprite2D
	if sprite != null:
		sprite.texture = definition.preview if definition != null else null
