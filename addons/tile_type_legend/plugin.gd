@tool
extends EditorPlugin

const ELEMENT_CATALOG_PATH := "res://resources/level_element_catalog.tres"

var legend_dock: EditorDock


func _enter_tree() -> void:
	legend_dock = EditorDock.new()
	legend_dock.title = "Level Palette"
	legend_dock.default_slot = EditorDock.DOCK_SLOT_RIGHT_BR
	legend_dock.custom_minimum_size = Vector2(250.0, 180.0)
	legend_dock.add_child(_create_palette())
	add_dock(legend_dock)
	legend_dock.make_visible()


func _exit_tree() -> void:
	if is_instance_valid(legend_dock):
		remove_dock(legend_dock)
		legend_dock.queue_free()


func _create_palette() -> VBoxContainer:
	var panel := VBoxContainer.new()
	panel.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	panel.size_flags_vertical = Control.SIZE_EXPAND_FILL

	var heading := Label.new()
	heading.text = "Dragon Island Level Palette"
	heading.add_theme_font_size_override("font_size", 16)
	panel.add_child(heading)

	var hint := Label.new()
	hint.text = "Stable keys for terrain and placed elements."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(hint)
	panel.add_child(HSeparator.new())

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	panel.add_child(scroll)

	var list := VBoxContainer.new()
	list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.add_child(list)

	var catalog := load(ELEMENT_CATALOG_PATH) as LevelElementCatalog
	if catalog == null:
		var error_label := Label.new()
		error_label.text = "Could not load the level element catalog."
		list.add_child(error_label)
		return panel

	_add_element_group(list, "Terrain", catalog.terrains)
	_add_element_group(list, "Objects", catalog.objects)
	_add_element_group(list, "Creatures", catalog.creatures)
	_add_element_group(list, "Future Creatures (art only)", catalog.creature_artwork)
	_add_element_group(list, "Traps", catalog.traps)
	_add_element_group(list, "Decorations", catalog.decorations)
	_add_element_group(list, "Markers", catalog.markers)
	return panel


func _add_element_group(parent: VBoxContainer, title: String, definitions: Array) -> void:
	if definitions.is_empty():
		return
	var heading := Label.new()
	heading.text = title
	heading.add_theme_font_size_override("font_size", 14)
	parent.add_child(heading)
	for definition in definitions:
		parent.add_child(_create_element_row(definition))
		parent.add_child(HSeparator.new())


func _create_element_row(definition: Resource) -> Control:
	var row := HBoxContainer.new()
	row.custom_minimum_size.y = 52.0
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_theme_constant_override("separation", 10)

	var preview := TextureRect.new()
	preview.texture = definition.get("preview") as Texture2D
	preview.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	preview.custom_minimum_size = Vector2(88.0, 48.0)
	preview.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	preview.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	preview.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	row.add_child(preview)

	var type_label := Label.new()
	type_label.text = str(definition.get("id"))
	type_label.add_theme_font_size_override("font_size", 15)
	type_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	type_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(type_label)
	return row
