import 'dart:async' as async;
import 'dart:ffi';
import 'dart:math' as math;
import 'package:godot_dart/godot_dart.dart';
import '../../core/di/service_locator.dart' as di;
import '../../core/runtime_shutdown.dart';
import '../../domain/bloc/design/design_cubit.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_event.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_state.dart';
import '../../domain/models/resource_kind.dart';
import '../../domain/models/resource_deletion.dart';
import 'camera_zoom.dart';
import 'grid_layout.dart';
import 'grid_renderer_3d.dart';
import 'resource_palette_3d.dart';
import 'resource_picker_draft.dart';
import 'resource_renderer_3d.dart';
import 'design_editor_3d.dart';
import 'resource_configuration_editor_3d.dart';
import 'workspace_3d.dart';

part 'isometric_3d_grid.g.dart';

@GodotScript()
class Isometric3DGrid extends Node3D {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<Isometric3DGrid> get sTypeInfo =>
      _$Isometric3DGridTypeInfo();
  @override
  ExtensionTypeInfo<Isometric3DGrid> get typeInfo => sTypeInfo;

  @pragma('vm:entry-point')
  Isometric3DGrid() : super();

  @pragma('vm:entry-point')
  Isometric3DGrid.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  static const layout = GridLayout3D();
  GridRenderer3D? _gridRenderer;
  IsomapGridBloc? _bloc;
  async.StreamSubscription<IsomapGridState>? _stateSubscription;
  ResourcePalette3D? _palette;
  DesignEditor3D? _designEditor;
  Workspace3D? _workspace;
  ResourceRenderer3D? _resourceRenderer;
  static const resourceScale = ResourceRenderer3D.resourceScale;
  final _cameraZoom = CameraZoom();
  bool _active = false;
  bool _ownsBloc = false;

  @override
  void vReady() {
    _active = true;
    final window = getTree()!.getRoot()!;
    window.setMinSize(
        Vector2i.fromXY(Workspace3D.minimumWidth, Workspace3D.minimumHeight));
    installRuntimeShutdownHook(window);
    Workspace3D.attach(this);
    _resourceRenderer = getNodeT<ResourceRenderer3D>('ResourceRoot')!;
    _gridRenderer = getNodeT<GridRenderer3D>('GridRoot')!;
    _gridRenderer!.configure(layout: layout);
    _resourceRenderer!.configure(layout: layout);
    _palette = getNodeT<ResourcePalette3D>(Workspace3D.resourceOverlay)!;
    _palette!.configure(onChosen: (kind, target) async {
      final bloc = _bloc;
      if (!_active ||
          !_hasActiveDesign ||
          _designBlocked ||
          bloc == null ||
          bloc.isClosed ||
          bloc.state.selected != target) {
        throw const ResourcePickerFailure(
            'The selected tile is no longer available.');
      }
      if (kind == ResourceKind.cloudStorage) {
        if (!di.sl.isRegistered<DesignCubit>()) {
          throw const ResourcePickerFailure(
              'Create or open a Design to configure Cloud Storage.');
        }
        final cubit = di.sl<DesignCubit>();
        cubit.openResourceConfiguration();
        if (cubit.state.configurationDraft == null) {
          throw ResourcePickerFailure(
              cubit.state.error ?? cubit.state.persistenceMessage);
        }
      } else {
        final alreadyPlaced = bloc.state.tiles[target] == kind;
        final applied = alreadyPlaced
            ? null
            : bloc.stream
                .firstWhere((state) =>
                    state.selected != target || state.tiles[target] == kind)
                .timeout(const Duration(seconds: 10));
        bloc.add(PlaceResource(kind));
        if (applied != null) {
          final result = await applied;
          if (result.selected != target || result.tiles[target] != kind) {
            throw const ResourcePickerFailure(
                'Placement was not applied to the selected tile.');
          }
        }
      }
    }, onPlaced: () {
      if (_active) _workspace?.dismissResources();
    }, onDismissRequested: () {
      if (_active) _workspace?.dismissResources();
    });
    // The camera angle is fixed: react to viewport changes instead of polling Godot
    // through Dart on every rendered frame. The connection is owned by this node.
    getViewport()!.sizeChanged.connect(this, _resizeWorkspace);
    Workspace3D.viewport(this).sizeChanged.connect(this, _fitCamera);
    // The isolated launcher registers a shared local-only BLoC. When this
    // scene is run by the application, reuse its existing DI registration.
    // If DI is unavailable, own a local diagnostic BLoC.
    try {
      if (di.sl.isRegistered<IsomapGridBloc>()) {
        _bloc = di.sl<IsomapGridBloc>();
      }
    } catch (_) {
      GD.pushWarning(Variant('[Isometric3DGrid] Using local selection state.'));
    }
    if (_bloc == null) {
      _bloc = IsomapGridBloc.local();
      _ownsBloc = true;
    }
    final bloc = _bloc!;
    _designEditor = getNodeT<DesignEditor3D>('DesignLayer/DesignControls')!;
    // Physical lifetime belongs to this composition root, not its attached
    // child. Reconfiguration of DesignControls only reuses this sibling.
    var configuration =
        hasNode(NodePath.fromString('DesignLayer/ConfigurationControls'))
            ? getNodeT<ResourceConfigurationEditor3D>(
                'DesignLayer/ConfigurationControls')
            : null;
    if (configuration == null) {
      final packed = ResourceLoader.singleton.load(
              'res://scenes/isometric_3d/resource_configuration_controls.tscn')!
          as PackedScene;
      getNodeT<Node>('DesignLayer')!.addChild(packed.instantiate()!);
      configuration = getNodeT<ResourceConfigurationEditor3D>(
          'DesignLayer/ConfigurationControls')!;
    }
    // Workspace/toolbar must exist before the editor publishes its first state.
    // Palette, grid and shared dependencies have already been initialized above.
    _workspace = getNodeT<Workspace3D>(Workspace3D.root)!;
    _workspace!.configure(
        hasActiveDesign: () => _hasActiveDesign,
        onResourcesOpened: () => _palette?.open(),
        onResourcesClosed: () => _palette?.close(),
        onToolbarChanged: (toolbar) {
          if (_active) _designEditor?.setToolbar(toolbar);
        },
        deleteResource: (target, action) {
          if (_active && !_designBlocked && !bloc.isClosed) {
            bloc.add(ResourceDeletionRequested(target, action: action));
          }
        },
        configureStorage: () {
          if (_active && !_designBlocked && di.sl.isRegistered<DesignCubit>()) {
            di.sl<DesignCubit>().openResourceConfiguration();
          }
        });
    _designEditor!.configure(
        cubit: di.sl.isRegistered<DesignCubit>() ? di.sl<DesignCubit>() : null,
        toolbar: _workspace!.designToolbar,
        configuration: configuration,
        onModalChanged: (open) {
          if (!_active) return;
          if (_gridRenderer!.isVisible() != _hasActiveDesign) {
            _renderState(bloc.state, blocked: open);
          } else {
            _renderPalette(bloc.state, blocked: open);
          }
        });
    _resizeWorkspace();
    _stateSubscription = bloc.stream.listen((state) {
      if (_active) _renderState(state);
    });
    _renderState(bloc.state);
    setProcessUnhandledInput(true);
    setProcessInput(true);
    GD.print(Variant(
        '[Isometric3DGrid] ${_gridRenderer!.tileCount} shared beveled tiles ready. '
        'active_design=$_hasActiveDesign '
        'bloc=${_ownsBloc ? "local" : "shared"} resources=${_resourceRenderer!.resourceCount}'));
  }

  @override
  void vInput(InputEvent? event) {
    if (_active && (_workspace?.isDeletionOpen ?? false)) {
      if (_workspace!.handleInput(event)) getViewport()!.setInputAsHandled();
      return;
    }
    if (_active && (_workspace?.isResourcesOpen ?? false)) {
      if (_workspace!.handleInput(event)) getViewport()!.setInputAsHandled();
      return;
    }
    if (_active && (_designEditor?.handleInput(event) ?? false)) {
      getViewport()!.setInputAsHandled();
      return;
    }
    if (_active &&
        !_designBlocked &&
        (_workspace?.handleInput(event) ?? false)) {
      getViewport()!.setInputAsHandled();
    }
  }

  @override
  void vUnhandledInput(InputEvent? event) {
    final bloc = _bloc;
    if (!_active ||
        !_hasActiveDesign ||
        _designBlocked ||
        bloc == null ||
        bloc.isClosed ||
        event is! InputEventMouseButton ||
        !event.isPressed()) {
      return;
    }
    final button = event.getButtonIndex();
    final wheel =
        button == MouseButton.wheelUp || button == MouseButton.wheelDown;
    if (!wheel && button != MouseButton.left) return;
    final rect = Workspace3D.canvasRect(this);
    if (!rect.hasPoint(event.getPosition()) ||
        (_workspace?.blocksPointer(event.getPosition()) ?? false)) {
      return;
    }
    if (wheel) {
      if (event.isCanceled()) return;
      if (_cameraZoom.applyWheel(
          zoomIn: button == MouseButton.wheelUp,
          wheelFactor: event.getFactor())) {
        _fitCamera();
      }
      // GUI scrolling runs before unhandled input. Keep the explicit panel
      // bounds guard above as scroll events may propagate beyond a Control.
      getViewport()!.setInputAsHandled();
      return;
    }
    final viewportSize = Workspace3D.viewport(this).getVisibleRect().size;
    final local = event.getPosition() - rect.position;
    final point = Vector2(
        x: local.x * viewportSize.x / rect.size.x,
        y: local.y * viewportSize.y / rect.size.y);
    final camera = Workspace3D.camera(this);
    final worldOrigin = camera.projectRayOrigin(point);
    final worldDirection = camera.projectRayNormal(point);
    // The ray and tile mapping use the same local axes, even if the scene
    // root is later translated or rotated. Camera/navigation is unchanged.
    final origin = toLocal(worldOrigin);
    final end = toLocal(worldOrigin + worldDirection);
    final position = layout.pickRay(
      origin: (x: origin.x, y: origin.y, z: origin.z),
      direction: (
        x: end.x - origin.x,
        y: end.y - origin.y,
        z: end.z - origin.z
      ),
    );
    if (position == null) return;
    bloc.add(TileClicked(position));
    getViewport()!.setInputAsHandled();
  }

  // Input permission belongs to shared state. Removing a presentation component
  // must not unblock the board while its request or modal state survives.
  bool get _designBlocked {
    final cubit =
        di.sl.isRegistered<DesignCubit>() ? di.sl<DesignCubit>() : null;
    return (_workspace?.isDeletionOpen ?? false) ||
        cubit != null && (cubit.state.modalOpen || cubit.state.pending);
  }

  bool get _hasActiveDesign =>
      di.sl.isRegistered<DesignCubit>() &&
      di.sl<DesignCubit>().state.active != null;

  void _renderState(IsomapGridState state, {bool? blocked}) {
    final available = _hasActiveDesign;
    _gridRenderer!.render(available: available, selected: state.selected);
    _resourceRenderer!
        .render(state.tiles, available: available, eligiblePositions: {
      for (final position in state.tiles.keys)
        if (_gridRenderer!.hasTile(position)) position
    });
    if (!available && state.selected != null) {
      _bloc?.add(const ClearTileSelection());
    }
    _renderPalette(state, blocked: blocked ?? _designBlocked);
  }

  void _renderPalette(IsomapGridState state, {required bool blocked}) {
    final cubit =
        di.sl.isRegistered<DesignCubit>() ? di.sl<DesignCubit>() : null;
    final canConfigure =
        cubit?.state.active != null && (cubit?.supportsPersistence ?? false);
    _palette?.render(state,
        blocked: blocked || !_hasActiveDesign, canConfigure: canConfigure);
    _workspace?.render(state,
        blocked: blocked,
        canConfigure: canConfigure,
        deletionTarget: cubit?.deletionTarget(),
        deletion: cubit?.state.deletion ?? const ResourceDeletionState());
  }

  @override
  void vExitTree() {
    _active = false;
    _designEditor?.dispose();
    _designEditor = null;
    _workspace?.dispose();
    final subscription = _stateSubscription;
    _stateSubscription = null;
    if (subscription != null) async.unawaited(subscription.cancel());
    final bloc = _bloc;
    _bloc = null;
    if (_ownsBloc && bloc != null) async.unawaited(bloc.close());
    _gridRenderer = null;
    _palette?.detach();
    _palette = null;
    _workspace = null;
    _resourceRenderer = null;
  }

  void _resizeWorkspace() {
    final size = getViewport()!.getVisibleRect().size;
    _workspace?.resize();
    _designEditor?.resize(size);
    _fitCamera();
  }

  void _fitCamera() {
    final size = Workspace3D.viewport(this).getVisibleRect().size;
    if (!size.x.isFinite || !size.y.isFinite || size.x <= 24 || size.y <= 24) {
      return;
    }
    // Fixed 45° yaw and 35.264° elevation. Reserve the maximum cube height
    // even when empty: placement must never zoom/pan the board. The conservative
    // envelope includes the board underside and a cube on any perimeter tile.
    const bottom = -GridLayout3D.tileHeight / 2;
    const top = GridLayout3D.tileHeight / 2 + resourceScale;
    final projectedWidth = (layout.width + layout.depth) / math.sqrt(2);
    final projectedHeight = (layout.width + layout.depth) / math.sqrt(6) +
        (top - bottom) * math.sqrt(2 / 3);
    final unitsPerPixel = math.max(
            projectedWidth / (size.x - 24), projectedHeight / (size.y - 24)) *
        1.04;
    final projectedCenter = (top + bottom) / 2 * math.sqrt(2 / 3);
    final cameraSize = _cameraZoom.cameraSize(unitsPerPixel * size.y);
    if (cameraSize == null) return;
    final camera = Workspace3D.camera(this);
    // Fit the full-window render viewport; UI overlays reserve no camera space.
    // Selection input maps the main viewport point to this canvas before picking.
    camera
      ..setOrthogonal(cameraSize, 0.1, 50)
      ..setVOffset(projectedCenter);
  }
}
