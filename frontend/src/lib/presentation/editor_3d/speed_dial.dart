import 'dart:ffi';
import 'package:godot_dart/godot_dart.dart';

part 'speed_dial.g.dart';

/// Local native interaction only. The workspace supplies availability and
/// coordinates sibling panels; global input continues through the editor.
@GodotScript()
class SpeedDial extends Control {
  @pragma('vm:entry-point')
  static ExtensionTypeInfo<SpeedDial> get sTypeInfo => _$SpeedDialTypeInfo();
  @override
  ExtensionTypeInfo<SpeedDial> get typeInfo => sTypeInfo;

  @pragma('vm:entry-point')
  SpeedDial() : super();

  @pragma('vm:entry-point')
  SpeedDial.withNonNullOwner(Pointer<Void> owner)
      : super.withNonNullOwner(owner);

  Button? _toggle, _resources, _inspect;
  Control? _actions;
  AnimationPlayer? _animation;
  final _disconnect = <void Function()>[];
  void Function()? _beforeToggle, _onResources, _onInspect;
  bool _active = false, _available = false, _expanded = false;

  bool get isExpanded => _expanded;

  /// Called explicitly by the parent after child ready, and after re-entry.
  /// Reconfiguration replaces callbacks; it never adds signal connections.
  void configure({
    required void Function() beforeToggle,
    required void Function() onResources,
    required void Function() onInspect,
  }) {
    _beforeToggle = beforeToggle;
    _onResources = onResources;
    _onInspect = onInspect;
  }

  @override
  void vEnterTree() {
    if (Engine.singleton.isEditorHint()) return;
    _active = true;
    // Godot calls ready only once for a retained instance. Bind again on
    // re-entry, using the same native children initialized by its first ready.
    if (_toggle != null) _bindSignals();
  }

  @override
  void vReady() {
    if (Engine.singleton.isEditorHint()) return;
    _toggle = getNodeT<Button>('Toggle')!;
    _resources = getNodeT<Button>('Actions/LibraryToggle')!;
    _inspect = getNodeT<Button>('Actions/InspectorToggle')!;
    _actions = getNodeT<Control>('Actions')!;
    _animation = getNodeT<AnimationPlayer>('AnimationPlayer')!;
    _bindSignals();
    setAvailable(_available);
    collapse();
  }

  void _connect(Signal0 signal, void Function() callback) {
    final key = signal.connect(this, callback);
    _disconnect.add(() => signal.disconnect(key));
  }

  void _bindSignals() {
    if (_disconnect.isNotEmpty) return;
    _connect(_toggle!.pressed, () {
      if (!_active || !_available) return;
      _beforeToggle?.call();
      toggle();
    });
    _connect(_resources!.pressed, () {
      if (!_active || !_available) return;
      collapse();
      _onResources?.call();
    });
    _connect(_inspect!.pressed, () {
      if (!_active || !_available) return;
      collapse();
      _onInspect?.call();
    });
    _connect(getTree()!.getRoot()!.focusExited, collapse);
  }

  void setAvailable(bool available) {
    _available = available;
    for (final button in [_toggle, _resources, _inspect]) {
      button?.setDisabled(!available);
    }
  }

  void expand() => _setExpanded(true);
  void collapse() => _setExpanded(false);
  void toggle() => _setExpanded(!_expanded);

  void _setExpanded(bool expanded) {
    _expanded = expanded && _active && _available;
    _actions?.setVisible(_expanded);
    _toggle
      ?..setText(_expanded ? '×' : '+')
      ..setTooltipText(
          _expanded ? 'Close workspace actions' : 'Open workspace actions');
    if (_expanded) {
      _animation?.play(name: 'expand');
    } else {
      // Closing has always been immediate, including during the 160 ms open.
      _animation?.stop();
    }
  }

  void focusToggle() {
    if (_active && _available) _toggle?.grabFocus();
  }

  /// Only actual buttons consume pointer input. The root and row gaps remain
  /// transparent to the existing workspace-to-grid input route.
  bool blocksPointer(Vector2 point) =>
      _active &&
      [
        _toggle,
        if (_expanded) ...[_resources, _inspect]
      ].any((button) =>
          button != null &&
          button.isVisibleInTree() &&
          button.getGlobalRect().hasPoint(point));

  @override
  void vExitTree() {
    _active = false;
    collapse();
    for (final disconnect in _disconnect) {
      disconnect();
    }
    _disconnect.clear();
    _beforeToggle = null;
    _onResources = null;
    _onInspect = null;
    setAvailable(false);
  }
}
