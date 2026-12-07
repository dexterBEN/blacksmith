// Native component boundary checks: no DI, BLoC, repositories or backend
// configuration is supplied to this standalone instance.
// ignore_for_file: avoid_relative_lib_imports
import 'dart:async' as async;
import 'package:godot_dart/godot_dart.dart';
import '../lib/presentation/editor_3d/speed_dial.dart';

Future<void> checkSpeedDialComponent(Node scene) async {
  final packed = ResourceLoader.singleton.load(
      'res://scenes/isometric_3d/speed_dial.tscn',
      typeHint: 'PackedScene')! as PackedScene;
  final dial = packed.instantiate()!.as<SpeedDial>()!;
  scene.addChild(dial);
  final id = dial.getInstanceId();
  final toggle = dial.getNodeT<Button>('Toggle')!;
  final resources = dial.getNodeT<Button>('Actions/LibraryToggle')!;
  final inspect = dial.getNodeT<Button>('Actions/InspectorToggle')!;
  final actions = dial.getNodeT<Control>('Actions')!;
  final animation = dial.getNodeT<AnimationPlayer>('AnimationPlayer')!;
  var toggles = 0, resourceCalls = 0, inspectCalls = 0, obsoleteCalls = 0;
  void configure() => dial.configure(
      beforeToggle: () => toggles++,
      onResources: () => resourceCalls++,
      onInspect: () => inspectCalls++);
  void closed() => _check(
      !dial.isExpanded &&
          !actions.isVisible() &&
          toggle.getText() == '+' &&
          !animation.isPlaying(),
      'Close is immediate and stops even an interrupted expansion.');

  try {
    _check(dial.isNodeReady(), 'Standalone attached child initializes safely.');
    closed();
    toggle.pressed.emit();
    resources.pressed.emit();
    inspect.pressed.emit();
    _check(toggles + resourceCalls + inspectCalls == 0 && toggle.isDisabled(),
        'An unconfigured standalone component has no application callbacks.');
    _check((animation.getAnimation('expand')!.getLength() - .16).abs() < 1e-6,
        'The existing native 160 ms expansion is retained.');

    for (var cycle = 0; cycle < 4; cycle++) {
      dial.configure(
          beforeToggle: () => obsoleteCalls++,
          onResources: () => obsoleteCalls++,
          onInspect: () => obsoleteCalls++);
      configure();
      configure();
      dial.setAvailable(true);
      final before = toggles;
      toggle.pressed.emit();
      _check(dial.isExpanded && animation.isPlaying(),
          'Native toggle starts the existing expansion.');
      await async.Future<void>.delayed(const Duration(milliseconds: 40));
      // Emit actual native Button signals without the input helper's animation
      // wait. Each pair interrupts/restarts expansion in the same event turn.
      for (var i = 0; i < 20; i++) {
        toggle.pressed.emit();
        if (i.isEven) {
          closed();
        } else {
          _check(
              dial.isExpanded &&
                  actions.isVisible() &&
                  toggle.getText() == '×' &&
                  animation.isPlaying(),
              'Rapid reopening has one consistent visual state.');
        }
      }
      _check(toggles == before + 21 && obsoleteCalls == 0,
          'Each native toggle delivers exactly one current callback.');
      // Match the existing input helper's native-animation settling budget.
      // A wall-clock delay alone need not include a software-rendered frame.
      for (var i = 0; i < 60 && animation.isPlaying(); i++) {
        await async.Future<void>.delayed(const Duration(milliseconds: 100));
      }
      _check(
          !animation.isPlaying() &&
              (actions.getModulate().a - 1).abs() < 1e-6 &&
              actions.getPosition().length < 1e-6,
          'Rapid toggles still finish at the original expansion endpoint.');
      resources.pressed.emit();
      closed();
      dial.expand();
      inspect.pressed.emit();
      closed();
      _check(
          resourceCalls == cycle + 1 &&
              inspectCalls == cycle + 1 &&
              obsoleteCalls == 0,
          'Resources and Inspect requests each reach the latest owner once.');
      dial.expand();
      scene.getTree()!.getRoot()!.focusExited.emit();
      closed();
      dial.setAvailable(false);
      final beforeDisabled = toggles + resourceCalls + inspectCalls;
      toggle.pressed.emit();
      resources.pressed.emit();
      inspect.pressed.emit();
      dial.expand();
      closed();
      _check(
          toggle.isDisabled() &&
              resources.isDisabled() &&
              inspect.isDisabled() &&
              toggles + resourceCalls + inspectCalls == beforeDisabled,
          'Unavailable buttons cannot issue requests, even via native signals.');

      if (cycle == 3) break;
      dial.setAvailable(true);
      dial.expand();
      scene.removeChild(dial);
      closed();
      toggle.pressed.emit();
      resources.pressed.emit();
      inspect.pressed.emit();
      scene.getTree()!.getRoot()!.focusExited.emit();
      _check(toggles + resourceCalls + inspectCalls == beforeDisabled,
          'Removed instances release button/window connections and callbacks.');
      scene.addChild(dial);
      _check(dial.isNodeReady() && dial.getInstanceId() == id,
          'The same ready instance can re-enter, without relying on ready again.');
      dial.setAvailable(true);
      resources.pressed.emit();
      _check(resourceCalls == cycle + 1,
          'Re-entry never restores callbacks to the previous owner.');
    }
    GD.print(Variant('BLACKSMITH_ISSUE94_COMPONENT_PASSED standalone=true '
        'rapid_toggles=84 resources_once=true inspect_once=true '
        'same_instance_reentries=3 focus_loss=true immediate_close=true'));
  } finally {
    dial.queueFree();
    await async.Future<void>.delayed(const Duration(milliseconds: 250));
  }
  _check(!GD.isInstanceIdValid(id), 'The standalone component is freed.');
}

void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}
