@tool
extends SceneTree

# Run only inside test-godot.py's disposable project. Saving the parent scene
# used to silently discard children added inside a non-editable scene instance.
const WORKSPACE = "res://scenes/isometric_3d/workspace_controls.tscn"
const SCENE = "res://main.tscn"
const CANVAS = "Body/Center/Canvas"
const DIAL = "Body/Center/SpeedDial"

func _initialize():
	for cycle in range(2):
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
			var saved = PackedScene.new()
			var result = saved.pack(scene)
			if result == OK:
				result = ResourceSaver.save(saved, path)
			scene.free()
			if result != OK:
				push_error("Could not save workspace regression fixture: " + path)
				quit(1)
				return
	print("BLACKSMITH_WORKSPACE_SCENE_SAVE_PASSED cycles=2 viewport=true camera=true dial_margins=true empty_defaults=true browser_attachment=true")
	quit()
