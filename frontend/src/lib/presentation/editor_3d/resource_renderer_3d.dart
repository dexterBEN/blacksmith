import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/models/grid_position.dart';
import '../../domain/models/resource_kind.dart';
import 'grid_layout.dart';
import 'resource_visuals_3d.dart';

part 'resource_renderer_3d.g.dart';

/// Scene-owned resource visuals, projected from authoritative presentation
/// inputs. No grid nodes, persistence identities, subscriptions or commands.
@GodotScript()
class ResourceRenderer3D extends Node3D {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<ResourceRenderer3D> get sTypeInfo =>
      _$ResourceRenderer3DTypeInfo();
  @override
  ExtensionTypeInfo<ResourceRenderer3D> get typeInfo => sTypeInfo;

  @pragma('vm:entry-point')
  ResourceRenderer3D() : super();

  @pragma('vm:entry-point')
  ResourceRenderer3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  static const resourceScale = 0.68;
  final _resources = <GridPos, ({ResourceKind kind, Node3D node})>{};
  final _resourceScenes = <ResourceKind, PackedScene>{};
  GridLayout3D? _layout;
  // Retained only to stage/reapply the latest supplied projection, never edited
  // independently. A null snapshot means no current projection after detach.
  Map<GridPos, ResourceKind>? _snapshot;
  Set<GridPos> _eligiblePositions = const {};
  bool _active = false, _initialized = false, _configured = false;
  bool _available = false;

  int get resourceCount => _resources.length;

  void configure({required GridLayout3D layout}) {
    if (layout.rows <= 0 || layout.cols <= 0) {
      throw ArgumentError('Grid dimensions must be positive.');
    }
    _layout = layout;
    _configured = true;
    _project();
  }

  /// Membership gates new visuals only. Keep the complete snapshot so stale
  /// kinds can still be removed while hidden, matching the original renderer.
  void render(Map<GridPos, ResourceKind> resources,
      {required bool available, required Set<GridPos> eligiblePositions}) {
    _snapshot = Map.unmodifiable(resources);
    _eligiblePositions = Set.unmodifiable(eligiblePositions);
    _available = available;
    _project();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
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
    setVisible(_available);
    final snapshot = _snapshot;
    // Configuration alone on reinsertion must not erase retained cubes before
    // the parent supplies its current authoritative snapshot.
    if (snapshot == null) return;
    for (final position in _resources.keys.toList()) {
      if (snapshot[position] != _resources[position]!.kind) {
        final previous = _resources.remove(position)!;
        removeChild(previous.node);
        previous.node.queueFree();
      }
    }
    if (!_available) return;
    for (final entry in snapshot.entries) {
      if (_resources.containsKey(entry.key) ||
          !_eligiblePositions.contains(entry.key)) {
        continue;
      }
      final packed = _resourceScenes.putIfAbsent(
          entry.value,
          () => ResourceLoader.singleton
              .load(resourceVisuals3D[entry.value]!.scenePath)! as PackedScene);
      final node = packed.instantiate()! as Node3D;
      final position = _layout!.worldPosition(entry.key);
      node
        ..setName('Resource_${entry.key.row}_${entry.key.col}')
        ..setPosition(Vector3(
            x: position.x, y: GridLayout3D.tileHeight / 2, z: position.z))
        ..setScale(
            Vector3(x: resourceScale, y: resourceScale, z: resourceScale));
      addChild(node);
      _resources[entry.key] = (kind: entry.value, node: node);
    }
  }

  @override
  void vExitTree() {
    _active = false;
    _configured = false;
    _available = false;
    _snapshot = null;
    _eligiblePositions = const {};
    // Preserve owned child references for same-instance reinsertion. Reconcile
    // them only after explicit configuration and a fresh projection. Native
    // scene destruction frees the children; unrelated children are never owned.
  }
}
