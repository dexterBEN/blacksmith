import 'dart:async' as async;
import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_state.dart';
import '../../domain/models/resource_deletion.dart';
import 'design_toolbar.dart';
import 'inspector_3d.dart';
import 'resource_palette_3d.dart';
import 'speed_dial.dart';
import 'workspace_layout.dart';

part 'workspace_3d.g.dart';

/// Scene-owned UI coordination and geometry. No editing/business state.
@GodotScript()
class Workspace3D extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<Workspace3D> get sTypeInfo =>
      _$Workspace3DTypeInfo();
  @override
  ExtensionTypeInfo<Workspace3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  Workspace3D() : super();
  @pragma('vm:entry-point')
  Workspace3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  late final ResourcePalette3D _resources;
  late final SpeedDial _dial;
  late final Inspector3D _inspector;
  late final Control _center, _emptyState;
  late final SubViewportContainer _canvas;
  final _toolbarControls = <Control>[];
  WorkspaceDesignToolbar? _designToolbar;
  String? _creationTooltip;
  void Function()? _configureStorage, _onResourcesOpened, _onResourcesClosed;
  void Function(ResourceDeletionTarget, ResourceDeletionAction)?
      _deleteResource;
  ResourceDeletionTarget? _deletionTarget;
  ResourceDeletionState _deletion = const ResourceDeletionState();
  void Function(DesignToolbarPort?)? _onToolbarChanged;
  bool Function()? _hasActiveDesign;
  void Function()? _releaseResize;
  IsomapGridState _state = IsomapGridState.initial();
  bool _active = false, _initialized = false, _configured = false;
  bool _bound = false, _activationQueued = false;
  bool _blocked = false, _hadSelection = false, _canConfigure = false;
  int _generation = 0;
  final layout = WorkspaceLayout();

  bool get _present => _active && _initialized && _configured && _bound;
  bool get _hasDesign => _hasActiveDesign?.call() ?? false;
  bool _current(int generation) => _present && generation == _generation;
  DesignToolbarPort? get designToolbar => _designToolbar;

  /// The parent configures this instance before binding the Design Editor.
  /// Re-entry needs explicit configuration; old owners are never resurrected.
  void configure({
    required void Function() configureStorage,
    required bool Function() hasActiveDesign,
    required void Function() onResourcesOpened,
    required void Function() onResourcesClosed,
    required void Function(DesignToolbarPort?) onToolbarChanged,
    void Function(ResourceDeletionTarget, ResourceDeletionAction)?
        deleteResource,
  }) {
    final replacing = _bound;
    detach();
    _configureStorage = configureStorage;
    _deleteResource = deleteResource;
    _hasActiveDesign = hasActiveDesign;
    _onResourcesOpened = onResourcesOpened;
    _onResourcesClosed = onResourcesClosed;
    _onToolbarChanged = onToolbarChanged;
    _configured = true;
    if (replacing || _activationQueued) {
      _queueActivation();
    } else {
      _activate();
    }
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    // Child enter callbacks follow ours; ready need not repeat on reinsertion.
    if (_initialized) _queueActivation();
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    if (!_initialized) {
      _center = getNodeT<Control>('Body/Center')!;
      _emptyState = getNodeT<Control>('EmptyState')!;
      _canvas = getNodeT<SubViewportContainer>('Body/Center/Canvas')!;
      _resources = getNodeT<ResourcePalette3D>('ResourcesOverlay')!;
      _dial = getNodeT<SpeedDial>('Body/Center/SpeedDial')!;
      _inspector = getNodeT<Inspector3D>('Body/Center/Inspector')!;
      for (final name in [
        'NewDesign',
        'OpenDesign',
        'SaveDesign',
        'CopyDesignId'
      ]) {
        _toolbarControls.add(getNodeT<Control>('Header/Rows/Actions/$name')!);
      }
      _initialized = true;
    }
    _activate();
  }

  void _queueActivation() {
    if (_activationQueued) return;
    _activationQueued = true;
    // Also lets an old resize/toolbar signal finish before changing its map.
    async.Timer.run(() {
      _activationQueued = false;
      _activate();
    });
  }

  void _activate() {
    if (!_active || !_initialized || !_configured || _bound) return;
    if (!_dial.isInsideTree() ||
        !_dial.isNodeReady() ||
        !_resources.isInsideTree() ||
        !_resources.isNodeReady() ||
        !_inspector.isInsideTree() ||
        !_inspector.isNodeReady()) {
      return;
    }
    final generation = _generation;
    final toolbar =
        WorkspaceDesignToolbar(this, creationTooltip: _creationTooltip);
    _creationTooltip ??= toolbar.creationTooltip;
    _designToolbar = toolbar;
    _bound = true;
    _dial.configure(
      beforeToggle: () {
        if (_current(generation)) _closePanels(focusMain: false);
      },
      onResources: () {
        if (_current(generation)) _request(WorkspacePanel.library, true);
      },
      onInspect: () {
        if (_current(generation)) _request(WorkspacePanel.inspector, true);
      },
    );
    _inspector.configure(
      onCloseRequested: () {
        if (_current(generation)) _request(WorkspacePanel.inspector, false);
      },
      onConfigureStorageRequested: () {
        if (_current(generation)) _configureStorage?.call();
      },
      onDeleteRequested: (target, action) {
        if (_current(generation)) _deleteResource?.call(target, action);
      },
    );
    final signal = _center.resized;
    final key = signal.connect(this, () {
      if (_current(generation)) resize();
    });
    _releaseResize = () => signal.disconnect(key);
    _renderCurrent();
    if (!_current(generation)) return;
    resize();
    if (_current(generation)) _onToolbarChanged?.call(_designToolbar);
  }

  void detach() {
    final wasBound = _bound;
    final resourcesWereOpen = layout.resolve(0).library;
    final closed = _onResourcesClosed, toolbarChanged = _onToolbarChanged;
    final generation = ++_generation;
    _configured = false;
    _bound = false;
    _hasActiveDesign = null;
    _deleteResource = null;
    _deletionTarget = null;
    _configureStorage = _onResourcesOpened = _onResourcesClosed = null;
    _onToolbarChanged = null;
    final release = _releaseResize;
    _releaseResize = null;
    if (release != null) {
      async.scheduleMicrotask(release);
      _queueActivation();
    }
    _designToolbar?.dispose(disableControls: _active && _initialized);
    _designToolbar = null;
    layout.request(WorkspacePanel.library, false);
    layout.request(WorkspacePanel.inspector, false);
    _hadSelection = false;
    if (_initialized) _inspector.detach();
    if (_active && _initialized) {
      _dial.collapse();
      _dial.setAvailable(false);
      _resources.setVisible(false);
    }
    if (resourcesWereOpen && generation == _generation) closed?.call();
    if (wasBound && generation == _generation) toolbarChanged?.call(null);
  }

  void dispose() => detach();

  @override
  void vExitTree() {
    _active = false;
    detach();
  }

  static const minimumWidth = WorkspaceLayout.minimumWindowWidth;
  static const minimumHeight = WorkspaceLayout.minimumWindowHeight;

  static void attach(Node scene) {
    // Keep the established world and all its nodes. A separate camera viewport
    // renders it across the full window, underneath the UI overlays.
    viewport(scene).setWorld_3d(scene.getViewport()!.findWorld_3d());
  }

  static const root = 'WorkspaceLayer/Workspace';
  static const emptyState = '$root/EmptyState';
  static const header = '$root/Header';
  static const status = '$header/Rows/Actions/ActiveDesign';
  static const toolbarButtons = [
    '$header/Rows/Actions/NewDesign',
    '$header/Rows/Actions/OpenDesign',
    '$header/Rows/Actions/SaveDesign',
    '$header/Rows/Actions/CopyDesignId',
  ];
  static const body = '$root/Body';
  static const center = '$body/Center';
  static const speedDial = '$center/SpeedDial';
  static const speedToggle = '$speedDial/Toggle';
  static const speedActions = '$speedDial/Actions';
  static const libraryToggle = '$speedActions/LibraryToggle';
  static const inspectorToggle = '$speedActions/InspectorToggle';
  static const resourceOverlay = '$root/ResourcesOverlay';
  static const sidebar = '$resourceOverlay/Dialog';
  static const resourceConfirm = '$sidebar/Content/Footer/Place';
  static const resourceCancel = '$sidebar/Content/Footer/Cancel';
  static const inspector = '$center/Inspector';
  static const details = '$inspector/Content/Scroll/Details';
  static const catalog = '$sidebar/Content/Scroll/Choices';
  static const canvas = '$center/Canvas';
  static const cameraPath = '$canvas/WorldViewport/Camera3D';

  static SubViewport viewport(Node scene) =>
      scene.getNodeT<SubViewport>('$canvas/WorldViewport')!;
  static Camera3D camera(Node scene) => scene.getNodeT<Camera3D>(cameraPath)!;
  static Rect2 canvasRect(Node scene) =>
      scene.getNodeT<SubViewportContainer>(canvas)!.getGlobalRect();

  void _closePanels({bool focusMain = false}) {
    final generation = _generation;
    final resourcesWereOpen = isResourcesOpen;
    layout.request(WorkspacePanel.library, false);
    if (resourcesWereOpen) _onResourcesClosed?.call();
    if (!_current(generation)) return;
    layout.request(WorkspacePanel.inspector, false);
    resize();
    if (focusMain && !_blocked && _hasDesign) {
      _dial.focusToggle();
    }
  }

  bool get isResourcesOpen => _present && _resources.isVisible();
  bool get isDeletionOpen => _present && _inspector.isDeletionOpen;

  void dismissResources() => _request(WorkspacePanel.library, false);

  void _request(WorkspacePanel panel, bool open) {
    if (!_present || (open && !_hasDesign)) return;
    final generation = _generation;
    _dial.collapse();
    final resourcesWereOpen = isResourcesOpen;
    layout.request(panel, open);
    resize();
    if (!_current(generation)) return;
    if (panel == WorkspacePanel.library && open) _onResourcesOpened?.call();
    if (!_current(generation)) return;
    if (resourcesWereOpen && !(panel == WorkspacePanel.library && open)) {
      _onResourcesClosed?.call();
    }
    if (!_current(generation)) return;
    if (!open) {
      if (!_blocked && _hasDesign) _dial.focusToggle();
      return;
    }
    if (panel == WorkspacePanel.library) {
      _resources.focusInitial();
    } else {
      _inspector.focusInitial();
    }
  }

  void resize() {
    if (!_present) return;
    final result = layout.resolve(getViewport()!.getVisibleRect().size.x);
    final size = _center.getSize();
    final inspectorHeight =
        380.0.clamp(0.0, (size.y - 36.0).clamp(0.0, double.infinity));
    _inspector.applyLayout(
      visible: result.inspector,
      position: Vector2(
          x: size.x - layout.inspectorWidth - 18,
          y: size.y - inspectorHeight - 18),
      size: Vector2(x: layout.inspectorWidth, y: inspectorHeight),
    );
    _resources.setVisible(result.library);
    _dial.setAvailable(_hasDesign && !_blocked && !result.library);
    _resources.resize(_canvas.getGlobalRect());
  }

  /// Full-screen transparent controls never block picking. Only live buttons
  /// and the visible popup rectangles consume canvas input.
  bool blocksPointer(Vector2 point) =>
      _present &&
      (isDeletionOpen ||
          _resources.blocksPointer(point) ||
          _dial.blocksPointer(point) ||
          _inspector.blocksPointer(point) ||
          _toolbarControls.any((control) {
            return control.isVisibleInTree() &&
                control.getGlobalRect().hasPoint(point);
          }));

  bool handleInput(InputEvent? event) {
    if (!_present) return false;
    if (isDeletionOpen) return _inspector.handleDeletionInput(event);
    if (isResourcesOpen) return _resources.handleInput(event);
    if (_blocked || !_hasDesign) return false;
    final panel = layout.resolve(getViewport()!.getVisibleRect().size.x);
    if (event is InputEventKey &&
        event.isPressed() &&
        !event.isEcho() &&
        event.getKeycode() == Key.escape) {
      if (_dial.isExpanded || panel.library || panel.inspector) {
        _dial.collapse();
        _closePanels(focusMain: true);
        return true;
      }
    }
    if (event is InputEventMouseButton &&
        event.isPressed() &&
        event.getButtonIndex() == MouseButton.left &&
        !blocksPointer(event.getPosition())) {
      _dial.collapse();
      _closePanels();
      // Outside clicks still reach the normal grid/UI input route.
    }
    return false;
  }

  void render(IsomapGridState state,
      {required bool blocked,
      required bool canConfigure,
      ResourceDeletionTarget? deletionTarget,
      ResourceDeletionState deletion = const ResourceDeletionState()}) {
    _state = state;
    _blocked = blocked;
    _canConfigure = canConfigure;
    _deletionTarget = deletionTarget;
    _deletion = deletion;
    _renderCurrent();
  }

  void _renderCurrent() {
    if (!_present) return;
    final generation = _generation;
    final state = _state;
    final blocked = _blocked, canConfigure = _canConfigure;
    final available = _hasDesign;
    _emptyState.setVisible(!available);
    _dial.setVisible(available);
    if (!available ||
        (blocked && !_deletion.pending) ||
        (_hadSelection && state.selected == null && !isResourcesOpen)) {
      _dial.collapse();
      _closePanels();
    }
    if (!_current(generation)) return;
    _dial.setAvailable(available && !blocked && !isResourcesOpen);
    _inspector.render(state,
        blocked: blocked,
        canConfigure: canConfigure,
        deletionTarget: _deletionTarget,
        deletion: _deletion);
    _hadSelection = state.selected != null;
  }

  /// Inverse of the canvas-local mapping used by the input route. Useful also
  /// for overlays/tests that project a world position into the main UI viewport.
  static Vector2 project(Node scene, Vector3 world) {
    final local = camera(scene).unprojectPosition(world);
    final rect = canvasRect(scene);
    final size = viewport(scene).getVisibleRect().size;
    return rect.position +
        Vector2(
            x: local.x * rect.size.x / size.x,
            y: local.y * rect.size.y / size.y);
  }
}

/// Workspace-local native toolbar adapter. No Cubit, DI or persistence access.
class WorkspaceDesignToolbar implements DesignToolbarPort {
  WorkspaceDesignToolbar(this._owner, {String? creationTooltip}) {
    Button button(String name) =>
        _owner.getNodeT<Button>('Header/Rows/Actions/$name')!;
    _new = button('NewDesign');
    _open = button('OpenDesign');
    _save = button('SaveDesign');
    _copy = button('CopyDesignId');
    _active = _owner.getNodeT<Label>('Header/Rows/Actions/ActiveDesign')!;
    _creationTooltip = creationTooltip ?? _new.getTooltipText();
  }

  final Control _owner;
  late final Button _new, _open, _save, _copy;
  late final Label _active;
  late final String _creationTooltip;
  String get creationTooltip => _creationTooltip;
  final _disconnect = <void Function()>[];
  int _generation = 0, _boundGeneration = -1, _signalDepth = 0;
  bool _disposed = false, _reconcileQueued = false;
  void Function(DesignToolbarIntent)? _onIntent;
  DesignToolbarViewState? _viewState;

  @override
  void Function() bind(void Function(DesignToolbarIntent) onIntent) {
    if (_disposed) return () {};
    final generation = ++_generation;
    _onIntent = onIntent;
    _viewState = null;
    _reconcile();
    return () {
      if (_disposed || generation != _generation) return;
      _generation++;
      _onIntent = null;
      _viewState = null;
      _reconcile();
    };
  }

  void _reconcile() {
    if (_signalDepth > 0) {
      if (!_reconcileQueued) {
        _reconcileQueued = true;
        async.scheduleMicrotask(() {
          _reconcileQueued = false;
          _reconcile();
        });
      }
      return;
    }
    for (final disconnect in _disconnect) {
      disconnect();
    }
    _disconnect.clear();
    _boundGeneration = -1;
    // Dispose must not fetch properties of native controls during tree teardown.
    if (_disposed) return;
    for (final button in [_new, _open, _save, _copy]) {
      button.setDisabled(true);
    }
    if (_onIntent == null) return;
    final generation = _boundGeneration = _generation;
    for (final entry in {
      _new: DesignToolbarIntent.newDesign,
      _open: DesignToolbarIntent.open,
      _save: DesignToolbarIntent.save,
      _copy: DesignToolbarIntent.copyId,
    }.entries) {
      final button = entry.key;
      final signal = button.pressed;
      final key = signal.connect(_owner, () {
        if (!_disposed &&
            generation == _generation &&
            button.isVisibleInTree() &&
            !button.isDisabled()) {
          _signalDepth++;
          try {
            _onIntent?.call(entry.value);
          } finally {
            _signalDepth--;
          }
        }
      });
      _disconnect.add(() => signal.disconnect(key));
    }
    _applyViewState();
  }

  @override
  void render(DesignToolbarViewState state) {
    if (_disposed || _onIntent == null) return;
    _viewState = state;
    if (_boundGeneration == _generation) _applyViewState();
  }

  void _applyViewState() {
    final state = _viewState;
    if (state == null || _disposed || _boundGeneration != _generation) return;
    _new
      ..setDisabled(!state.newEnabled)
      ..setTooltipText(state.creationUnavailableReason ?? _creationTooltip);
    _open.setDisabled(!state.openEnabled);
    _save
      ..setDisabled(!state.saveEnabled)
      ..setText(state.saveText)
      ..setTooltipText(state.saveTooltip);
    _copy.setDisabled(!state.copyEnabled);
    _active
      ..setText(state.activeText)
      ..setTooltipText(state.activeTooltip);
  }

  void _focus(Button button) {
    if (!_disposed &&
        _boundGeneration == _generation &&
        _disconnect.isNotEmpty &&
        button.isVisibleInTree() &&
        !button.isDisabled()) {
      button.grabFocus();
    }
  }

  @override
  void focusNew() => _focus(_new);
  @override
  void focusOpen() => _focus(_open);

  void dispose({bool disableControls = true}) {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _onIntent = null;
    _viewState = null;
    if (disableControls) {
      for (final button in [_new, _open, _save, _copy]) {
        button.setDisabled(true);
      }
    }
    _reconcile();
  }
}
