import 'dart:async' as async;
import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_state.dart';
import '../../domain/models/grid_position.dart';
import '../../domain/models/resource_kind.dart';
import 'resource_visuals_3d.dart';
import 'resource_picker_draft.dart';

part 'resource_palette_3d.g.dart';

/// Scene-local presentation and draft. The parent owns visibility policy and
/// the placement callback; this component has no services or grid subscription.
@GodotScript()
class ResourcePalette3D extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<ResourcePalette3D> get sTypeInfo =>
      _$ResourcePalette3DTypeInfo();
  @override
  ExtensionTypeInfo<ResourcePalette3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  ResourcePalette3D() : super();
  @pragma('vm:entry-point')
  ResourcePalette3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  final _draft = ResourcePickerDraft();
  IsomapGridState _state = IsomapGridState.initial();
  bool _blocked = false, _canConfigure = false;
  bool _active = false, _initialized = false, _configured = false;
  bool _projecting = false, _resizing = false, _reconcileQueued = false;
  int _generation = 0, _session = 0, _boundGeneration = -1, _signalDepth = 0;
  int? _deliveredSession;
  Object? _placementContext;
  Future<void> Function(ResourceKind, GridPos, Object)? _onChosen;
  void Function()? _onPlaced, _onDismissRequested;
  late Label _guidance, _feedback;
  late Button _confirm, _close, _cancel;
  late Control _dialog;
  Rect2? _bounds;
  final _buttons = <({Button button, ResourceKind kind})>[];
  final _disconnect = <void Function()>[];

  bool get _present => _active && _initialized && _configured;
  bool get _interactive =>
      _present && !_projecting && !_blocked && isVisibleInTree();

  /// Explicit ownership transfer, including for a retained instance's re-entry.
  /// Configuration lifetime is independent of each open/close draft session.
  void configure({
    required Future<void> Function(ResourceKind, GridPos, Object) onChosen,
    required void Function() onPlaced,
    required void Function() onDismissRequested,
  }) {
    _generation++;
    close();
    _configured = true;
    _onChosen = onChosen;
    _onPlaced = onPlaced;
    _onDismissRequested = onDismissRequested;
    _reconcile();
    _project();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    _reconcile();
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _guidance = getNodeT<Label>('Dialog/Content/Guidance')!;
    _feedback = getNodeT<Label>('Dialog/Content/Feedback')!;
    _confirm = getNodeT<Button>('Dialog/Content/Footer/Place')!;
    _close = getNodeT<Button>('Dialog/Content/Heading/Close')!;
    _cancel = getNodeT<Button>('Dialog/Content/Footer/Cancel')!;
    _dialog = getNodeT<Control>('Dialog')!;
    for (final entry in resourceVisuals3D.entries) {
      _buttons.add((
        button: getNodeT<Button>(
            'Dialog/Content/Scroll/Choices/${entry.value.buttonName}')!,
        kind: entry.key
      ));
    }
    _initialized = true;
    _reconcile();
    _project();
  }

  void _connect(Signal0 signal, void Function() callback) {
    final generation = _generation;
    final key = signal.connect(this, () {
      if (!_present || generation != _generation) return;
      _signalDepth++;
      try {
        callback();
      } finally {
        _signalDepth--;
      }
    });
    // Capture the signal itself: releasing after native teardown must not fetch
    // a signal property from a freed Button wrapper.
    _disconnect.add(() => signal.disconnect(key));
  }

  void _reconcile() {
    if (_signalDepth > 0) {
      if (!_reconcileQueued) {
        _reconcileQueued = true;
        // Signal0 iterates a live map in 0.11.0. Reentrant configuration revokes
        // old callbacks immediately, but changes subscriptions after iteration.
        async.scheduleMicrotask(() {
          _reconcileQueued = false;
          _reconcile();
        });
      }
      return;
    }
    if (_present && _boundGeneration == _generation) return;
    for (final disconnect in _disconnect) {
      disconnect();
    }
    _disconnect.clear();
    _boundGeneration = -1;
    if (!_present) return;
    _boundGeneration = _generation;
    _connect(_confirm.pressed, () {
      if (_interactive && !_confirm.isDisabled()) async.unawaited(_submit());
    });
    for (final choice in _buttons) {
      _connect(choice.button.pressed, () {
        if (!_interactive || choice.button.isDisabled()) return;
        _draft.choose(choice.kind);
        _project();
      });
    }
    _connect(_close.pressed, _dismiss);
    _connect(_cancel.pressed, _dismiss);
    _connect(_dialog.minimumSizeChanged, () {
      final bounds = _bounds;
      if (bounds != null) resize(bounds);
    });
  }

  void open() {
    if (!_present) return;
    _session++;
    _deliveredSession = null;
    _placementContext = _state.placementContext;
    _draft.open(_state.selected);
    _project();
  }

  void close() {
    _session++;
    _deliveredSession = null;
    _placementContext = null;
    _draft.close();
  }

  /// Revokes ownership without cancelling already-dispatched business work.
  void detach() {
    _generation++;
    close();
    if (_active && _initialized) {
      setVisible(false);
      for (final button in [
        _confirm,
        _close,
        _cancel,
        for (final choice in _buttons) choice.button
      ]) {
        button.setDisabled(true);
      }
    }
    _configured = false;
    _onChosen = null;
    _onPlaced = null;
    _onDismissRequested = null;
    _reconcile();
  }

  @override
  void vExitTree() {
    _active = false;
    detach();
  }

  bool get _eligible =>
      _draft.chosen != null &&
      _buttons.any((choice) =>
          choice.kind == _draft.chosen && !choice.button.isDisabled());

  Future<void> _submit() async {
    if (!_interactive ||
        !_draft.canConfirm(eligible: _eligible) ||
        _deliveredSession == _session) {
      return;
    }
    final generation = _generation, session = _session;
    final chosen = _onChosen!, placed = _onPlaced!;
    final context = _placementContext!;
    bool current() =>
        _present && generation == _generation && session == _session;
    final result = _draft.confirm(
        eligible: _eligible,
        place: (kind, target) => chosen(kind, target, context));
    // The callback can synchronously close/reconfigure/remove this instance.
    if (current()) _project();
    final success = await result;
    if (!current()) return;
    if (success) {
      _deliveredSession = session;
      placed();
    } else if (_draft.active) {
      _project();
    }
  }

  void _dismiss() {
    if (_interactive && !_draft.pending) _onDismissRequested?.call();
  }

  void render(IsomapGridState state,
      {bool blocked = false, bool canConfigure = false}) {
    _state = state;
    _blocked = blocked;
    _canConfigure = canConfigure;
    _draft.observe(state.selected,
        contextChanged: !identical(_placementContext, state.placementContext));
    _project();
  }

  void _project() {
    if (!_present || _projecting) return;
    _projecting = true;
    try {
      final selected = _state.selected;
      final hasSelection = selected != null && _state.contains(selected);
      final enabled =
          !_blocked && hasSelection && !_draft.pending && !_draft.invalidated;
      final persisted = _state.resources[selected]?.id != null;
      for (final choice in _buttons) {
        final button = choice.button;
        final storage = choice.kind == ResourceKind.cloudStorage;
        final available = !storage ||
            _canConfigure &&
                (_state.resources[selected] == null ||
                    _state.resources[selected]?.kind ==
                        ResourceKind.cloudStorage);
        final canChoose = enabled &&
            available &&
            (!persisted || _state.resources[selected]?.kind == choice.kind);
        button.setDisabled(!canChoose);
        button.setFocusMode(
            canChoose ? ControlFocusMode.focusAll : ControlFocusMode.focusNone);
        button.setTooltipText(storage && !_canConfigure
            ? 'Create or open a Design to configure Cloud Storage.'
            : storage && !available
                ? 'Choose an empty tile or an existing Cloud Storage resource.'
                : persisted && !canChoose && hasSelection
                    ? 'Replacing a persisted resource is not supported. Choose another tile.'
                    : !hasSelection
                        ? '${resourceVisuals3D[choice.kind]!.label} · Select a tile first'
                        : storage
                            ? 'Configure Cloud Storage'
                            : resourceVisuals3D[choice.kind]!.label);
        button.setPressedNoSignal(_draft.chosen == choice.kind);
      }
      final target = _draft.active ? _draft.target : selected;
      _guidance.setText(target == null
          ? 'Select a tile first'
          : 'Selected tile: (${target.row}, ${target.col})');
      _confirm
        ..setDisabled(!_draft.canConfirm(eligible: _eligible))
        ..setText(_draft.pending ? 'Placing…' : 'Place Resource');
      _close.setDisabled(_draft.pending);
      _cancel.setDisabled(_draft.pending);
      final message = _draft.error;
      _feedback
        ..setText(message ?? '')
        ..setTooltipText(message ?? '')
        ..setVisible(message != null);
    } finally {
      _projecting = false;
    }
  }

  void focusInitial() {
    if (!_interactive) return;
    for (final choice in _buttons) {
      if (!choice.button.isDisabled()) {
        choice.button.grabFocus();
        return;
      }
    }
    if (!_close.isDisabled()) _close.grabFocus();
  }

  void resize(Rect2 canvasBounds) {
    _bounds = canvasBounds;
    if (!_present || _resizing) return;
    _resizing = true;
    try {
      final width = 520.0
          .clamp(0.0, (canvasBounds.size.x - 32).clamp(0.0, double.infinity));
      final height = 500.0
          .clamp(0.0, (canvasBounds.size.y - 32).clamp(0.0, double.infinity));
      _dialog
        ..setSize(Vector2(x: width, y: height))
        ..setPosition(canvasBounds.position -
            getGlobalRect().position +
            Vector2(
                x: (canvasBounds.size.x - width) / 2,
                y: (canvasBounds.size.y - height) / 2));
    } finally {
      _resizing = false;
    }
  }

  bool blocksPointer(Vector2 point) => _present && isVisibleInTree();

  /// Called only by the existing root/Workspace input route; never a separate
  /// global Godot input handler. The backdrop consumes input without dismissal.
  bool handleInput(InputEvent? event) {
    if (!_present || !isVisibleInTree()) return false;
    if (event is InputEventKey && event.isPressed() && !event.isEcho()) {
      if (event.getKeycode() == Key.escape) {
        _dismiss();
        return true;
      }
      final controls = [
        _close,
        for (final choice in _buttons) choice.button,
        _cancel,
        _confirm
      ].where((b) => !b.isDisabled() && b.isVisibleInTree()).toList();
      final focused = controls.indexWhere((b) => b.hasFocus());
      if (event.getKeycode() == Key.tab) {
        if (controls.isNotEmpty) {
          controls[(focused + (event.isShiftPressed() ? -1 : 1)) %
                  controls.length]
              .grabFocus();
        }
        return true;
      }
      if (focused < 0) {
        if (controls.isNotEmpty) controls.first.grabFocus();
        return true;
      }
    }
    if (event is InputEventMouseButton) {
      return !_dialog.getGlobalRect().hasPoint(event.getPosition());
    }
    if (event is InputEventMouseMotion) {
      return !_dialog.getGlobalRect().hasPoint(event.getPosition());
    }
    return false;
  }
}
