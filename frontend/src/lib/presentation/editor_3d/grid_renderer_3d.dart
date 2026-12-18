import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/models/grid_position.dart';
import 'grid_layout.dart';

part 'grid_renderer_3d.g.dart';

/// Scene-owned tile visuals. Layout and selection are supplied by the root;
/// this component has no input handler, state subscription or resource cubes.
@GodotScript()
class GridRenderer3D extends Node3D {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<GridRenderer3D> get sTypeInfo =>
      _$GridRenderer3DTypeInfo();
  @override
  ExtensionTypeInfo<GridRenderer3D> get typeInfo => sTypeInfo;

  @pragma('vm:entry-point')
  GridRenderer3D() : super();

  @pragma('vm:entry-point')
  GridRenderer3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  final _tiles = <GridPos, MeshInstance3D>{};
  GridLayout3D? _layout, _boardLayout;
  Material? _baseMaterial, _selectionMaterial;
  GridPos? _selected;
  bool _active = false, _initialized = false, _configured = false;
  bool _available = false;

  int get tileCount => _tiles.length;
  bool hasTile(GridPos position) => _tiles.containsKey(position);

  /// Safe before ready and on repeated configuration. Only changed dimensions
  /// require rebuilding the board; the root continues to own coordinate mapping.
  void configure({required GridLayout3D layout}) {
    if (layout.rows <= 0 || layout.cols <= 0) {
      throw ArgumentError('Grid dimensions must be positive.');
    }
    _layout = layout;
    _configured = true;
    _project();
  }

  void render({required bool available, required GridPos? selected}) {
    _available = available;
    _selected = available ? selected : null;
    _project();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    // A retained instance may enter again without another ready notification.
    // Hide its old projection until the parent explicitly configures it again.
    if (!_configured) setVisible(false);
    _project();
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _initialized = true;
    _project();
  }

  void _project() {
    if (!_active || !_initialized || !_configured) return;
    if (_available) _ensureTiles();
    setVisible(_available);
    // These are native render caches, not a second authority for selection.
    for (final entry in _tiles.entries) {
      entry.value.setMaterialOverride(
        entry.key == _selected ? _selectionMaterial : _baseMaterial,
      );
    }
    GD.print(
        Variant('[Isometric3DGrid] Selected tile: ${_selected ?? "none"}'));
  }

  void _ensureTiles() {
    final layout = _layout!;
    if (_tiles.isNotEmpty &&
        _boardLayout?.rows == layout.rows &&
        _boardLayout?.cols == layout.cols) {
      return;
    }
    // Remove only our tiles when dimensions change, never sibling resources.
    for (final tile in _tiles.values) {
      removeChild(tile);
      tile.queueFree();
    }
    _tiles.clear();
    _baseMaterial = null;
    final scene = ResourceLoader.singleton
        .load('res://scenes/isometric_3d/tile.tscn')! as PackedScene;
    _selectionMaterial ??= ResourceLoader.singleton
        .load('res://scenes/isometric_3d/selection_material.tres')! as Material;
    for (var row = 0; row < layout.rows; row++) {
      for (var col = 0; col < layout.cols; col++) {
        final position = layout.worldPosition(GridPos(row, col));
        final tile = scene.instantiate()! as MeshInstance3D;
        tile
          ..setName('Tile_${row}_$col')
          ..setPosition(Vector3(x: position.x, y: position.y, z: position.z));
        addChild(tile);
        _baseMaterial ??= tile.getMaterialOverride();
        _tiles[GridPos(row, col)] = tile;
      }
    }
    _boardLayout = layout;
  }

  @override
  void vExitTree() {
    _active = false;
    _configured = false;
    _available = false;
    _selected = null;
    // Native children share this scene's lifetime. Keep their references across
    // same-instance reinsertion: clearing the map here would duplicate the board.
    // Actual scene destruction frees the tiles and their material references.
  }
}
