@tool
extends SceneTree

# Run only inside test-godot.py's disposable project. Saving the parent scene
# used to silently discard children added inside a non-editable scene instance.
const WORKSPACE = "res://scenes/isometric_3d/workspace_controls.tscn"
const SCENE = "res://main.tscn"
const CANVAS = "Body/Center/Canvas"
const DIAL = "Body/Center/SpeedDial"
const CONFIGURATION = "res://scenes/isometric_3d/resource_configuration_controls.tscn"
const DESIGN = "res://scenes/isometric_3d/design_controls.tscn"

func _save_design():
	var packed = ResourceLoader.load(DESIGN, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	var scene = packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
	var browser = scene.get_node_or_null("DesignBrowser")
	if not scene is Control or scene.get_script() == null or scene.get_script().resource_path != "res://src/lib/presentation/editor_3d/design_editor_3d.dart" or scene.mouse_filter != Control.MOUSE_FILTER_IGNORE or scene.theme.resource_path != "res://scenes/isometric_3d/workspace_dark.tres" or scene.anchor_right != 1.0 or scene.anchor_bottom != 1.0:
		push_error("Design Editor attachment/theme/layout lost after editor save")
		scene.free()
		return false
	if scene.get_child_count() != 2 or scene.get_child(0).name != "Shade" or scene.get_child(1) != browser or scene.get_node("Shade").visible or not scene.get_node("Shade/Dialog/Name") is LineEdit or browser.get_script() == null or browser.get_script().resource_path != "res://src/lib/presentation/editor_3d/design_browser_3d.dart":
		push_error("Design Editor children/browser attachment lost after editor save")
		scene.free()
		return false
	var saved = PackedScene.new()
	var result = saved.pack(scene)
	if result == OK:
		result = ResourceSaver.save(saved, DESIGN)
	scene.free()
	return result == OK

func _save_configuration():
	var packed = ResourceLoader.load(CONFIGURATION, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	var scene = packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
	var shade = scene.get_node_or_null("Shade")
	var dialog = scene.get_node_or_null("Shade/Dialog")
	if not scene is Control or scene.mouse_filter != Control.MOUSE_FILTER_IGNORE or scene.get_script() == null or scene.get_script().resource_path != "res://src/lib/presentation/editor_3d/resource_configuration_editor_3d.dart" or not shade is ColorRect or shade.visible or shade.mouse_filter != Control.MOUSE_FILTER_STOP or not dialog is Panel:
		push_error("Configuration attachment/visibility/filters lost after editor save")
		scene.free()
		return false
	if scene.theme.resource_path != "res://scenes/isometric_3d/workspace_dark.tres" or scene.anchor_right != 1.0 or scene.anchor_bottom != 1.0 or not dialog.get_node("Json") is TextEdit or not dialog.get_node("FeedbackScroll") is ScrollContainer or dialog.get_node("Consent").text != "I approve this target and possible Google Cloud charges.":
		push_error("Configuration theme/layout/controls lost after editor save")
		scene.free()
		return false
	var saved = PackedScene.new()
	var result = saved.pack(scene)
	if result == OK:
		result = ResourceSaver.save(saved, CONFIGURATION)
	scene.free()
	if result != OK:
		push_error("Could not save configuration regression fixture")
	return result == OK

const PALETTE = "res://scenes/isometric_3d/resource_palette.tscn"

func _check_palette(scene):
	if not scene is Control or scene.get_script() == null or scene.get_script().resource_path != "res://src/lib/presentation/editor_3d/resource_palette_3d.dart" or scene.visible or scene.mouse_filter != Control.MOUSE_FILTER_STOP or scene.z_index != 10 or scene.theme.resource_path != "res://scenes/isometric_3d/workspace_dark.tres" or scene.anchor_right != 1.0 or scene.anchor_bottom != 1.0:
		return false
	if scene.get_child_count() != 2 or scene.get_child(0).name != "Scrim" or scene.get_child(1).name != "Dialog" or not scene.get_node("Dialog") is PanelContainer:
		return false
	var content = scene.get_node("Dialog/Content")
	var names = []
	for child in content.get_children():
		names.append(str(child.name))
	if names != ["Heading", "Description", "Scroll", "Guidance", "Feedback", "Footer"]:
		return false
	var group = scene.get_node("Dialog/Content/Scroll/Choices/CloudStorage").button_group
	for name in ["CloudStorage", "ComputeEngine", "CloudVpn", "CloudLoadBalancing"]:
		var button = scene.get_node("Dialog/Content/Scroll/Choices/" + name)
		if not button is Button or button.custom_minimum_size.y != 64.0 or button.button_group != group or button.icon == null:
			return false
	return group != null and group.resource_local_to_scene and scene.get_node("Dialog/Content/Footer/Place") is Button

func _save_palette():
	var packed = ResourceLoader.load(PALETTE, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
	var scene = packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
	# Godot deliberately shares local resources in editor edit-state instances.
	# Prove runtime independence separately, before saving the editable instance.
	var first = packed.instantiate()
	var second = packed.instantiate()
	var valid = _check_palette(scene) and _check_palette(first) and _check_palette(second) and first.get_node("Dialog/Content/Scroll/Choices/CloudStorage").button_group != second.get_node("Dialog/Content/Scroll/Choices/CloudStorage").button_group
	first.free()
	second.free()
	if not valid:
		push_error("Palette attachment, independent group, hierarchy or visuals lost after editor save")
		scene.free()
		return false
	var saved = PackedScene.new()
	var result = saved.pack(scene)
	if result == OK:
		result = ResourceSaver.save(saved, PALETTE)
	scene.free()
	return result == OK

func _initialize():
	for cycle in range(2):
		if not _save_palette():
			quit(1)
			return
		if not _save_design():
			quit(1)
			return
		if not _save_configuration():
			quit(1)
			return
		for path in [WORKSPACE, SCENE]:
			var packed = ResourceLoader.load(path, "PackedScene", ResourceLoader.CACHE_MODE_IGNORE)
			var scene = packed.instantiate(PackedScene.GEN_EDIT_STATE_MAIN)
			var prefix = "" if path == WORKSPACE else "WorkspaceLayer/Workspace/"
			var viewport = scene.get_node_or_null(prefix + CANVAS + "/WorldViewport")
			if not viewport is SubViewport or not viewport.get_node_or_null("Camera3D") is Camera3D:
				push_error("Workspace viewport/camera missing after editor save: " + path)
				scene.free()
				quit(1)
				return
			var dial = scene.get_node_or_null(prefix + DIAL)
			if not dial is Control or not is_equal_approx(dial.offset_left, 18.0) or not is_equal_approx(dial.offset_bottom, -18.0):
				push_error("Speed Dial margins changed after editor save: " + path)
				scene.free()
				quit(1)
				return
			var welcome = scene.get_node_or_null(prefix + "EmptyState")
			if dial.get_script() == null or dial.get_script().resource_path != "res://src/lib/presentation/editor_3d/speed_dial.dart":
				push_error("Speed Dial script lost after editor save: " + path)
				scene.free()
				quit(1)
				return
			var invalid_defaults = dial.visible or not welcome is Control or not welcome.visible
			if path == SCENE:
				var editor = scene.get_node_or_null("DesignLayer/DesignControls")
				if not editor is Control or editor.get_script() == null or editor.get_script().resource_path != "res://src/lib/presentation/editor_3d/design_editor_3d.dart" or scene.get_node("DesignLayer").get_child_count() != 1:
					push_error("Design Editor attachment or sibling serialization changed")
					scene.free()
					quit(1)
					return
				invalid_defaults = invalid_defaults or scene.get_node("GridRoot").visible or scene.get_node("ResourceRoot").visible
			if invalid_defaults:
				push_error("Empty workspace defaults changed after editor save: " + path)
				scene.free()
				quit(1)
				return
			if path == SCENE:
				var browser = scene.get_node_or_null("DesignLayer/DesignControls/DesignBrowser")
				if not browser is Control or browser.visible or browser.get_node("RowTemplate").visible or browser.get_script() == null or browser.get_script().resource_path != "res://src/lib/presentation/editor_3d/design_browser_3d.dart":
					push_error("Design Browser attachment/defaults lost after editor save")
					scene.free()
					quit(1)
					return
			var palette = scene.get_node_or_null(prefix + "ResourcesOverlay")
			if palette == null or not _check_palette(palette) or palette.get_index() != palette.get_parent().get_child_count() - 1:
				push_error("Palette original path/order or packed attachment lost")
				scene.free()
				quit(1)
				return
			var saved = PackedScene.new()
			var result = saved.pack(scene)
			if result == OK:
				result = ResourceSaver.save(saved, path)
			scene.free()
			if result != OK:
				push_error("Could not save workspace regression fixture: " + path)
				quit(1)
				return
	print("BLACKSMITH_WORKSPACE_SCENE_SAVE_PASSED cycles=2 viewport=true camera=true dial_margins=true empty_defaults=true browser_attachment=true configuration_attachment=true design_editor_attachment=true sibling_not_serialized=true palette_attachment=true palette_independent_group=true palette_order=true")
	quit()
