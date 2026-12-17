"""Bounded pre-import exclusions for the Dart-free native cube fixture."""
import importlib.util
from pathlib import Path
import tempfile
import unittest

MODULE = Path(__file__).resolve().parents[1] / 'preview/preview-resource-cubes.py'
spec = importlib.util.spec_from_file_location('preview_resource_cubes', MODULE)
preview = importlib.util.module_from_spec(spec)
spec.loader.exec_module(preview)


class NativePreviewAttachments(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.project = Path(self.temporary.name)
        self.scenes = self.project / 'scenes/isometric_3d'
        self.scenes.mkdir(parents=True)
        for scene, script in [('workspace_controls.tscn', 'workspace_3d.dart'),
                              ('speed_dial.tscn', 'speed_dial.dart'),
                              ('resource_palette.tscn', 'resource_palette_3d.dart'),
                              ('inspector.tscn', 'inspector_3d.dart'),
                              ('design_browser.tscn', 'design_browser_3d.dart'),
                              ('design_controls.tscn', 'design_editor_3d.dart'),
                              ('resource_configuration_controls.tscn',
                               'resource_configuration_editor_3d.dart')]:
            (self.scenes / scene).write_text(
                '[gd_scene load_steps=3 format=3]\n'
                '[ext_resource type="Texture2D" path="res://icon.svg" id="1_icon"]\n'
                '[ext_resource type="Script" uid="uid://fixture-script" '
                f'path="res://src/lib/presentation/editor_3d/{script}" id="2_script"]\n'
                '[node name="Component" type="Control"]\n'
                'script = ExtResource("2_script")\n'
                'visible = false\nanchor_right = 1.0\n'
                '[node name="Icon" type="TextureRect" parent="."]\n'
                'texture = ExtResource("1_icon")\n')

    def test_strips_known_attachments_and_preserves_native_resources(self):
        preview.strip_dart_attachments(self.project)
        for path in self.scenes.glob('*.tscn'):
            contents = path.read_text()
            self.assertNotIn('.dart', contents)
            self.assertNotIn('script =', contents)
            self.assertIn('load_steps=2', contents)
            self.assertIn('texture = ExtResource("1_icon")', contents)
            self.assertIn('visible = false\nanchor_right = 1.0', contents)

    def test_repeated_strip_preserves_already_native_scenes(self):
        preview.strip_dart_attachments(self.project)
        first = {p: p.read_bytes() for p in self.scenes.glob('*.tscn')}
        preview.strip_dart_attachments(self.project)
        self.assertEqual(first, {p: p.read_bytes() for p in first})

    def test_rejects_unexpected_dart_reference_before_import(self):
        for location in ['unexpected.tscn', 'speed_dial.tscn', 'resource_palette.tscn',
                         'workspace_controls.tscn',
                         'inspector.tscn',
                         'design_controls.tscn',
                         'resource_configuration_controls.tscn']:
            with self.subTest(location=location):
                path = self.scenes / location
                previous = path.read_text() if path.exists() else None
                path.write_text((previous or '[gd_scene format=3]\n') +
                    '[ext_resource type="Script" path="res://unexpected.dart" id="99"]\n')
                with self.assertRaisesRegex(RuntimeError, 'retains a Dart dependency'):
                    preview.strip_dart_attachments(self.project)
                if previous is None:
                    path.unlink()
                else:
                    path.write_text(previous)

    def test_configuration_exclusion_preserves_real_theme_and_hierarchy(self):
        source = MODULE.parents[1].parent / 'scenes/isometric_3d/resource_configuration_controls.tscn'
        original = source.read_bytes()
        target = self.scenes / source.name
        # Works before and after attachment; the source scene is never edited.
        target.write_bytes(original)
        preview.strip_dart_attachments(self.project)
        contents = target.read_text()
        self.assertNotIn('.dart', contents)
        self.assertIn('theme = ExtResource("1_theme")', contents)
        self.assertIn('[node name="Shade" type="ColorRect" parent="."]\nvisible = false', contents)
        self.assertIn('[node name="Json" type="TextEdit" parent="Shade/Dialog"]', contents)
        self.assertIn('I approve this target and possible Google Cloud charges.', contents)
        self.assertEqual(source.read_bytes(), original)

    def test_design_editor_exclusion_preserves_real_browser_and_dialog(self):
        source = MODULE.parents[1].parent / 'scenes/isometric_3d/design_controls.tscn'
        original = source.read_bytes()
        target = self.scenes / source.name
        target.write_bytes(original)
        preview.strip_dart_attachments(self.project)
        contents = target.read_text()
        self.assertNotIn('design_editor_3d.dart', contents)
        self.assertIn('theme = ExtResource("1_theme")', contents)
        self.assertIn('[node name="Shade" type="ColorRect" parent="."]\nvisible = false', contents)
        self.assertIn('[node name="DesignBrowser" parent="." instance=ExtResource("2_browser")]', contents)
        self.assertEqual(source.read_bytes(), original)


    def test_palette_exclusion_preserves_local_resources_and_node_order(self):
        source = MODULE.parents[1].parent / 'scenes/isometric_3d/resource_palette.tscn'
        original = source.read_bytes()
        target = self.scenes / source.name
        target.write_bytes(original)
        preview.strip_dart_attachments(self.project)
        contents = target.read_text()
        self.assertNotIn('.dart', contents)
        self.assertIn('theme = ExtResource("1_theme")', contents)
        self.assertIn('resource_local_to_scene = true', contents)
        self.assertIn('region = Rect2(256, 256, 256, 256)', contents)
        self.assertIn('[node name="ResourcesOverlay" type="Control"]', contents)
        self.assertIn('[node name="Scrim" type="ColorRect" parent="."]', contents)
        self.assertIn('[node name="Place" type="Button" parent="Dialog/Content/Footer"]', contents)
        self.assertLess(contents.index('[node name="Guidance"'), contents.index('[node name="Feedback"'))
        for name in ['CloudStorage', 'ComputeEngine', 'CloudVpn', 'CloudLoadBalancing']:
            self.assertIn(f'[node name="{name}" type="Button" parent="Dialog/Content/Scroll/Choices"]', contents)
        self.assertEqual(source.read_bytes(), original)


    def test_inspector_exclusion_preserves_theme_layout_and_controls(self):
        source = MODULE.parents[1].parent / 'scenes/isometric_3d/inspector.tscn'
        original = source.read_bytes()
        target = self.scenes / source.name
        target.write_bytes(original)
        preview.strip_dart_attachments(self.project)
        contents = target.read_text()
        self.assertNotIn('.dart', contents)
        self.assertNotIn('script =', contents)
        self.assertIn('load_steps=2', contents)
        self.assertIn('[node name="Inspector" type="PanelContainer"]', contents)
        self.assertIn('theme = ExtResource("1_theme")', contents)
        root = contents.split('[node name="Inspector" type="PanelContainer"]', 1)[1].split('[node ', 1)[0]
        properties = dict(line.split(' = ', 1) for line in root.splitlines() if ' = ' in line)
        self.assertEqual(properties['visible'], 'false')
        self.assertEqual(properties['custom_minimum_size'], 'Vector2(240, 0)')
        # Godot omits properties at their native defaults when saving the scene.
        self.assertEqual(properties.get('mouse_filter', '0'), '0')
        self.assertEqual(properties['z_index'], '2')
        self.assertIn('horizontal_scroll_mode = 0', contents)
        self.assertIn('[node name="Close" type="Button" parent="Content/Heading"]', contents)
        for name in ['Coordinates', 'Kind', 'Placement', 'Identity', 'Deployment']:
            self.assertIn(f'[node name="{name}" type="Label" parent="Content/Scroll/Details"]', contents)
            if name != 'Identity':
                label = contents.split(f'[node name="{name}" type="Label" parent="Content/Scroll/Details"]', 1)[1].split('[node ', 1)[0]
                self.assertIn('custom_minimum_size = Vector2(1, 0)', label)
        self.assertIn('[node name="Configure" type="Button" parent="Content/Scroll/Details"]', contents)
        self.assertIn('Close Inspector without deselecting the tile', contents)
        self.assertIn('Saving configuration does not deploy.', contents)
        self.assertEqual(source.read_bytes(), original)


    def test_workspace_exclusion_preserves_world_and_attached_children(self):
        source = MODULE.parents[1].parent / 'scenes/isometric_3d/workspace_controls.tscn'
        original = source.read_bytes()
        target = self.scenes / source.name
        target.write_bytes(original)
        preview.strip_dart_attachments(self.project)
        contents = target.read_text()
        self.assertNotIn('.dart', contents)
        self.assertNotIn('script =', contents)
        self.assertIn('load_steps=6', contents)
        self.assertIn('[node name="Workspace" type="Control"]', contents)
        self.assertIn('theme = ExtResource("1_theme")', contents)
        self.assertIn('mouse_filter = 2', contents)
        self.assertIn('[node name="WorldViewport" type="SubViewport" parent="Body/Center/Canvas"]', contents)
        self.assertIn('[node name="Camera3D" type="Camera3D" parent="Body/Center/Canvas/WorldViewport"]', contents)
        for name, parent, resource in [('Inspector', 'Body/Center', '8_inspector'),
                                       ('SpeedDial', 'Body/Center', '6_dial'),
                                       ('ResourcesOverlay', '.', '7_palette')]:
            self.assertIn(f'[node name="{name}" parent="{parent}" instance=ExtResource("{resource}")]', contents)
        self.assertEqual(source.read_bytes(), original)


if __name__ == '__main__':
    unittest.main()
