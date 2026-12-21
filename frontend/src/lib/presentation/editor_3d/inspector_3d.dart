import 'dart:async' as async;
import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';
import '../../domain/bloc/isomap_grid/isomap_grid_state.dart';
import '../../domain/models/resource_kind.dart';
import '../../domain/models/resource_deletion.dart';
import 'resource_visuals_3d.dart';

part 'inspector_3d.g.dart';

/// Scene-local projection and native controls. Workspace owns panel policy;
/// the composition root owns configuration eligibility and business commands.
@GodotScript()
class Inspector3D extends PanelContainer {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<Inspector3D> get sTypeInfo =>
      _$Inspector3DTypeInfo();
  @override
  ExtensionTypeInfo<Inspector3D> get typeInfo => sTypeInfo;
  @pragma('vm:entry-point')
  Inspector3D() : super();
  @pragma('vm:entry-point')
  Inspector3D.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  final _labels = <String, Label>{};
  final _disconnect = <void Function()>[];
  late Button _close, _configure, _delete;
  late Label _deletionFeedback;
  late ConfirmationDialog _confirmationDialog;
  ResourceDeletionTarget? _deletionTarget;
  ResourceDeletionState _deletion = const ResourceDeletionState();
  ResourceDeletionConfirmation? _confirmation;
  void Function(ResourceDeletionTarget, ResourceDeletionAction)?
      _onDeleteRequested;
  void Function()? _onCloseRequested, _onConfigureStorageRequested;
  IsomapGridState _state = IsomapGridState.initial();
  bool _active = false, _initialized = false, _configured = false;
  bool _blocked = false, _canConfigure = false, _reconcileQueued = false;
  int _signalDepth = 0;

  bool get _present => _active && _initialized && _configured;

  /// Replace callbacks without adding connections. A retained instance needs
  /// explicit configuration again after exit, even if ready does not repeat.
  void configure({
    required void Function() onCloseRequested,
    required void Function() onConfigureStorageRequested,
    void Function(ResourceDeletionTarget, ResourceDeletionAction)?
        onDeleteRequested,
  }) {
    _cancelDeletion();
    _onCloseRequested = onCloseRequested;
    _onConfigureStorageRequested = onConfigureStorageRequested;
    _onDeleteRequested = onDeleteRequested;
    _configured = true;
    _reconcileSignals();
    _project();
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    if (_initialized) _confirmationDialog.setVisible(false);
    if (_initialized && !_configured) setVisible(false);
    _reconcileSignals();
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _close = getNodeT<Button>('Content/Heading/Close')!;
    _configure = getNodeT<Button>('Content/Scroll/Details/Configure')!;
    _delete = getNodeT<Button>('Content/Scroll/Details/Delete')!;
    _deletionFeedback =
        getNodeT<Label>('Content/Scroll/Details/DeletionFeedback')!;
    _confirmationDialog = getNodeT<ConfirmationDialog>('DeletionConfirmation')!;
    _confirmationDialog.setVisible(false);
    for (final name in [
      'Coordinates',
      'Kind',
      'Name',
      'Placement',
      'Identity',
      'Deployment'
    ]) {
      _labels[name] = getNodeT<Label>('Content/Scroll/Details/$name')!;
    }
    _initialized = true;
    _reconcileSignals();
    _project();
  }

  void _connect(Button button, void Function() action) {
    final signal = button.pressed;
    final key = signal.connect(this, () {
      if (!_present ||
          _blocked ||
          !button.isVisibleInTree() ||
          button.isDisabled()) {
        return;
      }
      _signalDepth++;
      try {
        action();
      } finally {
        _signalDepth--;
      }
    });
    // Keep the signal itself so teardown never fetches it from a freed button.
    _disconnect.add(() => signal.disconnect(key));
  }

  void _reconcileSignals() {
    if (_signalDepth > 0) {
      if (!_reconcileQueued) {
        _reconcileQueued = true;
        // Signal0 in 0.11.0 iterates a live map. Revoke callbacks immediately,
        // but defer unbinding if a callback removes its own component.
        async.scheduleMicrotask(() {
          _reconcileQueued = false;
          _reconcileSignals();
        });
      }
      return;
    }
    if (_present) {
      if (_disconnect.isNotEmpty) return;
      _connect(_close, () => _onCloseRequested?.call());
      _connect(_configure, () => _onConfigureStorageRequested?.call());
      _connect(_delete, _openDeletion);
      final confirmed = _confirmationDialog.confirmed;
      final cancel = _confirmationDialog.canceled;
      final confirmKey = confirmed.connect(this, () {
        _signalDepth++;
        try {
          final snapshot = _confirmation;
          if (_present &&
              !_blocked &&
              snapshot != null &&
              snapshot.matches(_deletionTarget, _deletion)) {
            _cancelDeletion();
            _onDeleteRequested?.call(snapshot.target, snapshot.action);
          } else {
            _cancelDeletion();
          }
        } finally {
          _signalDepth--;
        }
      });
      final cancelKey = cancel.connect(this, _cancelDeletion);
      _disconnect.add(() => confirmed.disconnect(confirmKey));
      _disconnect.add(() => cancel.disconnect(cancelKey));
    } else {
      for (final disconnect in _disconnect) {
        disconnect();
      }
      _disconnect.clear();
    }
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
    _project();
  }

  void _project() {
    if (!_present) return;
    if (_confirmation != null &&
        (_blocked || !_confirmation!.matches(_deletionTarget, _deletion))) {
      _cancelDeletion();
    }
    _close.setDisabled(_blocked);
    final position = _state.selected;
    final resource = _state.resources[position];
    void label(String name, String text) {
      _labels[name]!
        ..setText(text)
        ..setTooltipText(text);
    }

    label(
        'Coordinates',
        position == null
            ? 'No tile selected'
            : 'Row ${position.row} · Column ${position.col}');
    label(
        'Kind',
        position == null
            ? 'Select a tile'
            : resource == null
                ? 'Empty tile'
                : resourceVisuals3D[resource.kind]!.label);
    label(
        'Placement',
        resource == null
            ? 'Open Resources to choose a resource.'
            : resource.id == null
                ? 'Local placement'
                : resource.configuration == null
                    ? 'Saved metadata · unconfigured'
                    : 'Saved configuration · revision ${resource.revision}');
    label('Identity', resource?.id == null ? '' : 'Resource: ${resource!.id}');
    label(
        'Name',
        resource == null ||
                resource.id == null &&
                    resource.kind != ResourceKind.cloudStorage
            ? ''
            : 'Name: ${resource.name}');
    label(
        'Deployment',
        resource == null
            ? ''
            : resource.deployment?.describe(resource.revision) ??
                (resource.kind == ResourceKind.cloudStorage
                    ? 'No deployment recorded'
                    : 'Local preview · deployment unavailable'));
    _configure.setVisible(position != null &&
        (resource == null || resource.kind == ResourceKind.cloudStorage));
    _configure.setDisabled(_blocked ||
        !_canConfigure ||
        position == null ||
        resource?.deletion != null ||
        _deletion.receipt != null ||
        _deletion.unresolved);
    final target = _deletionTarget;
    final confirmation =
        target == null ? null : ResourceDeletionConfirmation(target, _deletion);
    _delete
      ..setVisible(resource != null)
      ..setText(_deletion.pending
          ? 'Deleting…'
          : confirmation?.label ?? 'Delete Resource')
      ..setDisabled(_blocked ||
          target == null ||
          target.blockedReason != null ||
          _onDeleteRequested == null);
    final relevant = _deletion.target?.position == position;
    _deletionFeedback.setText(target?.blockedReason ??
        (relevant && _deletion.message.isNotEmpty
            ? _deletion.message
            : resource?.deletion?.message ?? ''));
  }

  bool get isDeletionOpen => _present && _confirmation != null;

  void _openDeletion() {
    final target = _deletionTarget;
    if (!_present ||
        _blocked ||
        target == null ||
        target.blockedReason != null) {
      return;
    }
    final confirmation =
        _confirmation = ResourceDeletionConfirmation(target, _deletion);
    _confirmationDialog
      ..setText(confirmation.description)
      ..setOkButtonText(confirmation.checks ? 'Check deletion' : 'Delete')
      ..popupCenteredClamped(minsize: Vector2i.fromXY(560, 260));
    _confirmationDialog.getCancelButton()!.grabFocus();
  }

  void _cancelDeletion() {
    _confirmation = null;
    if (_present) _confirmationDialog.setVisible(false);
  }

  bool handleDeletionInput(InputEvent? event) {
    if (!isDeletionOpen) return false;
    if (event is InputEventKey &&
        event.isPressed() &&
        !event.isEcho() &&
        event.getKeycode() == Key.escape) {
      _cancelDeletion();
      return true;
    }
    return false;
  }

  void applyLayout(
      {required bool visible,
      required Vector2 position,
      required Vector2 size}) {
    if (!_present) return;
    setVisible(visible);
    setPosition(position);
    setSize(size);
  }

  void focusInitial() {
    if (_present && !_blocked && isVisibleInTree()) _close.grabFocus();
  }

  bool blocksPointer(Vector2 point) =>
      _present && isVisibleInTree() && getGlobalRect().hasPoint(point);

  void detach() {
    final hide = _present;
    _cancelDeletion();
    _configured = false;
    _onCloseRequested = null;
    _onConfigureStorageRequested = null;
    _onDeleteRequested = null;
    _deletionTarget = null;
    if (hide) setVisible(false);
    _reconcileSignals();
  }

  @override
  void vExitTree() {
    _active = false;
    detach();
  }
}
