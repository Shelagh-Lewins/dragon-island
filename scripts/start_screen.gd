extends Control

const GAME_SCENE_PATH := "res://scenes/game.tscn"


func _ready() -> void:
	var background := ColorRect.new()
	background.color = Color("172027")
	background.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	background.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(background)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(center)

	var menu := VBoxContainer.new()
	menu.custom_minimum_size = Vector2(420.0, 0.0)
	menu.add_theme_constant_override("separation", 16)
	center.add_child(menu)

	var title := Label.new()
	title.text = "DRAGON ISLAND"
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	title.add_theme_font_size_override("font_size", 32)
	title.add_theme_color_override("font_color", Color("f1dfbd"))
	menu.add_child(title)

	var subtitle := Label.new()
	subtitle.text = "Choose a level"
	subtitle.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	subtitle.add_theme_font_size_override("font_size", 18)
	subtitle.add_theme_color_override("font_color", Color("b5c0b7"))
	menu.add_child(subtitle)

	var spacer := Control.new()
	spacer.custom_minimum_size.y = 14.0
	menu.add_child(spacer)

	_add_level_button(menu, "Underhill", "res://scenes/underhill.tscn")
	_add_level_button(menu, "Deeper", "res://scenes/deeper.tscn")


func _add_level_button(parent: VBoxContainer, level_name: String, level_path: String) -> void:
	var button := Button.new()
	button.text = level_name
	button.custom_minimum_size = Vector2(320.0, 58.0)
	button.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	button.add_theme_font_size_override("font_size", 20)
	button.pressed.connect(_start_level.bind(level_name, level_path))
	parent.add_child(button)


func _start_level(level_name: String, level_path: String) -> void:
	var game_scene := load(GAME_SCENE_PATH) as PackedScene
	var level_scene := load(level_path) as PackedScene
	if game_scene == null or level_scene == null:
		push_error("Could not load game scene or selected level: %s" % level_path)
		return

	var game := game_scene.instantiate()
	var template_level := game.get_node("Level")
	game.remove_child(template_level)
	template_level.free()

	var level := level_scene.instantiate()
	level.name = "Level"
	game.add_child(level)
	game.set("level_display_name", level_name)

	get_tree().root.add_child(game)
	get_tree().current_scene = game
	queue_free()
