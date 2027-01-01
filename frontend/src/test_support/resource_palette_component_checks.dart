// Real attached palette, native controls, and controlled asynchronous completions.
// ignore_for_file: avoid_relative_lib_imports
import 'dart:async' as async;
import 'package:godot_dart/godot_dart.dart';
import 'package:http/http.dart' as http;
import '../lib/data/repositories/design_repository.dart';
import '../lib/data/repositories/resource_repository.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_event.dart';
import '../lib/domain/models/design.dart';
import '../lib/presentation/editor_3d/workspace_3d.dart';
import '../godot_dart_scripts.g.dart';
import '../lib/core/di/service_locator.dart' as di;
import '../lib/domain/bloc/design/design_cubit.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_state.dart';
import '../lib/domain/models/grid_position.dart';
import '../lib/domain/models/placed_resource.dart';
import '../lib/domain/models/resource_kind.dart';
import '../lib/presentation/editor_3d/resource_palette_3d.dart';
import '../lib/presentation/editor_3d/resource_picker_draft.dart';
import '../lib/presentation/editor_3d/resource_visuals_3d.dart';

const _target = GridPos(2, 3);
const _other = GridPos(1, 1);
// Repeated projections belong to this same fixture context.
final _fixtureContext = Object();
IsomapGridState _state(
        {GridPos? selected = _target, PlacedResource? resource}) =>
    IsomapGridState(
        rows: 6,
        cols: 6,
        placementContext: _fixtureContext,
        selected: selected,
        resources: resource == null ? {} : {_target: resource});
void _check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> _frame(SceneTree tree) async {
  await tree.processFrame.asFuture(tree);
  await tree.processFrame.asFuture(tree);
}

InputEventKey _key(Key key, {bool shift = false, bool echo = false}) =>
    InputEventKey()
      ..setKeycode(key)
      ..setPressed(true)
      ..setShiftPressed(shift)
      ..setEcho(echo);

void main() {
  populateScriptResolver();
  GD.print(Variant('BLACKSMITH_RESOURCE_PALETTE_COMPONENT_READY'));
  if (Engine.singleton.isEditorHint()) return;
  async.Timer.run(() async {
    final tree = Engine.singleton.getMainLoop()! as SceneTree;
    try {
      while (tree.getCurrentScene() == null) {
        await _frame(tree);
      }
      tree.getRoot()!
        ..setFlag(WindowFlags.flagMousePassthrough, true)
        ..setFlag(WindowFlags.flagNoFocus, true);
      tree.getCurrentScene()!.getViewport()!
        ..setDisableInput(false)
        ..call('notify_mouse_entered');
      _check(
          !di.sl.isRegistered<DesignCubit>() &&
              !di.sl.isRegistered<IsomapGridBloc>(),
          'No DI.');
      await _component(tree);
      _check(
          !di.sl.isRegistered<DesignCubit>() &&
              !di.sl.isRegistered<IsomapGridBloc>(),
          'Standalone palette never registers services.');
      await _integrated(tree);
      GD.print(Variant(
          'BLACKSMITH_ISSUE103_COMPONENT_PASSED no_di=true http=0 reentries=3 independent=true pending=true stale_success=true stale_failure=true reentrant=true native_keyboard=true sizes=3'));
      tree.quit();
    } catch (e, stack) {
      GD.print(Variant('BLACKSMITH_ISSUE103_COMPONENT_FAILED $e\n$stack'));
      tree.quit(exitCode: 1);
    }
  });
}

Future<void> _component(SceneTree tree) async {
  final parent = tree.getCurrentScene()!;
  final packed = ResourceLoader.singleton
      .load('res://scenes/isometric_3d/resource_palette.tscn')! as PackedScene;
  ResourcePalette3D create(String name) {
    final value = packed.instantiate()!.as<ResourcePalette3D>()!;
    value.setName(name);
    parent.addChild(value);
    _check(identical(parent.getNodeT<ResourcePalette3D>(name), value),
        'Typed attached instance.');
    return value;
  }

  var stagedCalls = 0;
  final staged = packed.instantiate()!.as<ResourcePalette3D>()!;
  staged.configure(onChosen: (_, __, ___) async {
    stagedCalls++;
  }, onPlaced: () {
    stagedCalls++;
  }, onDismissRequested: () {
    stagedCalls++;
  });
  staged.render(_state(), canConfigure: true);
  parent.addChild(staged);
  staged.setVisible(true);
  staged.open();
  staged.focusInitial();
  _check(
      staged
              .getNodeT<Button>('Dialog/Content/Scroll/Choices/CloudStorage')!
              .hasFocus() &&
          stagedCalls == 0,
      'Pre-entry configure/render stages safely until ready.');
  staged.detach();
  parent.removeChild(staged);
  staged.queueFree();
  await _frame(tree);
  var p = create('Palette');
  Button button(String path) => p.getNodeT<Button>('Dialog/Content/$path')!;
  Button row(ResourceKind kind) =>
      button('Scroll/Choices/${resourceVisuals3D[kind]!.buttonName}');
  Button place() => button('Footer/Place');
  Label feedback() => p.getNodeT<Label>('Dialog/Content/Feedback')!;
  var calls = 0, placed = 0, dismissed = 0, obsolete = 0;
  async.Completer<void>? held;
  Future<void> choose(ResourceKind kind, GridPos target, Object context) {
    _check(target == _target, 'Original captured target.');
    _check(identical(context, _fixtureContext), 'Original captured context.');
    calls++;
    return held!.future;
  }

  void configure() => p.configure(
      onChosen: choose,
      onPlaced: () {
        placed++;
        p.close();
        p.setVisible(false);
      },
      onDismissRequested: () {
        dismissed++;
        p.close();
        p.setVisible(false);
      });
  void open({IsomapGridState? state, bool canConfigure = true}) {
    p.render(state ?? _state(), canConfigure: canConfigure);
    p.resize(p.getViewport()!.getVisibleRect());
    p.setVisible(true);
    p.open();
    p.focusInitial();
  }

  p.setVisible(true);
  row(ResourceKind.computeEngine).pressed.emit();
  place().pressed.emit();
  _check(calls == 0, 'Unconfigured signals inert.');
  configure();
  open(state: _state(selected: null));
  _check(
      p.getNodeT<Label>('Dialog/Content/Guidance')!.getText() ==
          'Select a tile first',
      'Null guidance.');
  _check(button('Heading/Close').hasFocus() && place().isDisabled(),
      'Null selection focuses Close.');
  open();
  _check(
      row(ResourceKind.cloudStorage).hasFocus(), 'First eligible row focused.');
  for (final kind in ResourceKind.values) {
    row(kind).pressed.emit();
    _check(
        resourceVisuals3D.keys.where((k) => row(k).isPressed()).single == kind,
        'Exclusive local choice.');
    _check(calls == 0 && !place().isDisabled(), 'Choice never places.');
  }
  final focused = row(ResourceKind.cloudVpn);
  focused.grabFocus();
  for (var i = 0; i < 10; i++) {
    p.render(_state(), canConfigure: true);
  }
  _check(calls == 0 && placed == 0 && dismissed == 0 && focused.hasFocus(),
      'Projection silent and retains focus.');
  p.render(_state(), canConfigure: false);
  row(ResourceKind.cloudStorage).pressed.emit();
  _check(
      row(ResourceKind.cloudStorage).isDisabled() &&
          row(ResourceKind.cloudStorage)
              .getTooltipText()
              .contains('Create or open'),
      'Capability tooltip.');
  open();
  row(ResourceKind.cloudStorage).pressed.emit();
  p.render(_state(), canConfigure: false);
  place().pressed.emit();
  _check(calls == 0 && place().isDisabled(),
      'Stale Storage choice cannot confirm.');
  const saved = PlacedResource(
      localKey: 'saved',
      kind: ResourceKind.cloudStorage,
      id: 'resource-id',
      revision: 7);
  open(state: _state(resource: saved));
  row(ResourceKind.computeEngine).pressed.emit();
  place().pressed.emit();
  _check(
      calls == 0 &&
          row(ResourceKind.computeEngine).isDisabled() &&
          !row(ResourceKind.cloudStorage).isDisabled(),
      'Persisted replacement denied, same kind allowed.');

  open();
  row(ResourceKind.computeEngine).pressed.emit();
  held = async.Completer<void>();
  place().pressed.emit();
  _check(calls == 1 && place().getText() == 'Placing…' && place().isDisabled(),
      'Pending before first yield.');
  for (var i = 0; i < 12; i++) {
    place().pressed.emit();
  }
  // The actual native GUI keyboard path must also respect the pending guard.
  place().grabFocus();
  for (final pressed in [true, false]) {
    p.getViewport()!.pushInput(
        InputEventKey()
          ..setKeycode(Key.enter)
          ..setPressed(pressed),
        inLocalCoords: true);
    await _frame(tree);
  }
  button('Heading/Close').pressed.emit();
  button('Footer/Cancel').pressed.emit();
  _check(p.handleInput(_key(Key.escape)) && dismissed == 0 && calls == 1,
      'No pending dismissal or duplicate command.');
  held.completeError(const ResourcePickerFailure('Typed fixture failure'));
  await _frame(tree);
  _check(
      feedback().getText() == 'Typed fixture failure' && !place().isDisabled(),
      'Typed failure and retry.');
  held = async.Completer<void>();
  place().pressed.emit();
  held.completeError(StateError('Generic fixture failure'));
  await _frame(tree);
  _check(
      feedback().getText() ==
          'Placement could not be completed. Please try again.',
      'Generic failure.');
  held = async.Completer<void>();
  place().pressed.emit();
  held.complete();
  await _frame(tree);
  _check(calls == 3 && placed == 1 && !p.isVisible(),
      'Successful current session closes exactly once.');

  open();
  row(ResourceKind.computeEngine).pressed.emit();
  p.render(_state(selected: _other), canConfigure: true);
  p.render(_state(), canConfigure: true);
  place().pressed.emit();
  _check(
      calls == 3 &&
          feedback().getText().contains('selected tile changed') &&
          place().isDisabled(),
      'Returning target stays invalid.');
  open();
  row(ResourceKind.computeEngine).pressed.emit();
  p.render(_state().copyWith(invalidatePlacement: true), canConfigure: true);
  place().pressed.emit();
  _check(calls == 3 && place().isDisabled(),
      'A replaced context invalidates the same-coordinate draft.');
  // Both old success and old error must leave a fresh session untouched.
  for (final failure in [
    null,
    const ResourcePickerFailure('Old typed'),
    StateError('Old generic')
  ]) {
    open();
    row(ResourceKind.computeEngine).pressed.emit();
    held = async.Completer<void>();
    place().pressed.emit();
    p.close();
    open();
    row(ResourceKind.cloudVpn).pressed.emit();
    final beforePlaced = placed;
    if (failure == null) {
      held.complete();
    } else {
      held.completeError(failure);
    }
    await _frame(tree);
    _check(
        p.isVisible() &&
            placed == beforePlaced &&
            row(ResourceKind.cloudVpn).isPressed() &&
            feedback().getText().isEmpty &&
            !place().isDisabled(),
        'Late completion cannot affect newer session.');
  }
  open();
  row(ResourceKind.computeEngine).pressed.emit();
  held = async.Completer<void>();
  place().pressed.emit();
  p.detach();
  final detachedCalls = calls;
  p.setVisible(true);
  row(ResourceKind.computeEngine).pressed.emit();
  place().pressed.emit();
  button('Heading/Close').pressed.emit();
  _check(calls == detachedCalls && dismissed == 0,
      'Detached live controls cannot dispatch.');
  configure();
  open();
  row(ResourceKind.cloudVpn).pressed.emit();
  held.complete();
  await _frame(tree);
  _check(p.isVisible() && placed == 1 && row(ResourceKind.cloudVpn).isPressed(),
      'Reconfigured owner ignores old completion.');

  // Reconfiguration and removal inside the native Signal0 iterator are
  // deliberately reentrant. Signal disconnect/rebind must wait until it exits.
  p.configure(
      onChosen: choose,
      onPlaced: () {
        obsolete++;
      },
      onDismissRequested: () {
        dismissed++;
        p.detach();
        configure();
        open();
      });
  open();
  button('Heading/Close').pressed.emit();
  await _frame(tree);
  _check(dismissed == 1 && p.isVisible(), 'Reentrant new owner remains open.');
  button('Footer/Cancel').pressed.emit();
  await _frame(tree);
  _check(dismissed == 2 && !p.isVisible() && obsolete == 0,
      'Exactly one current dismiss callback after rebind.');
  for (var cycle = 0; cycle < 3; cycle++) {
    configure();
    open();
    p.configure(
        onChosen: choose,
        onPlaced: () {
          obsolete++;
        },
        onDismissRequested: () {
          dismissed++;
          parent.removeChild(p);
        });
    button('Heading/Close').pressed.emit();
    await _frame(tree);
    _check(!p.isInsideTree(), 'Removed in native callback.');
    parent.addChild(p);
    configure();
    open();
    button('Footer/Cancel').pressed.emit();
    await _frame(tree);
  }
  _check(dismissed == 8 && obsolete == 0,
      'Three retained-instance cycles, callbacks once.');

  p.configure(onChosen: (_, __, ___) {
    final completion = async.Completer<void>();
    held = completion;
    p.detach();
    configure();
    open();
    return completion.future;
  }, onPlaced: () {
    obsolete++;
  }, onDismissRequested: () {
    obsolete++;
  });
  open();
  row(ResourceKind.computeEngine).pressed.emit();
  place().pressed.emit();
  held!.complete();
  await _frame(tree);
  _check(p.isVisible() && place().isDisabled() && obsolete == 0,
      'Reentrant placement reconfiguration guarded before and after await.');
  row(ResourceKind.cloudVpn).pressed.emit();
  _check(!place().isDisabled(),
      'Reentrant new owner functional after signal returns.');

  configure();
  open();
  _check(
      p.handleInput(_key(Key.tab)) &&
          row(ResourceKind.computeEngine).hasFocus(),
      'Forward focus trap.');
  _check(
      p.handleInput(_key(Key.tab, shift: true)) &&
          row(ResourceKind.cloudStorage).hasFocus(),
      'Reverse focus trap.');
  final outside = Vector2(x: 1, y: 1);
  _check(
      p.blocksPointer(outside) &&
          p.handleInput(InputEventMouseButton()
            ..setPosition(outside)
            ..setPressed(true)),
      'Scrim consumes outside click.');
  _check(p.isVisible() && !p.handleInput(_key(Key.escape, echo: true)),
      'Echo does not dismiss.');
  _check(p.handleInput(_key(Key.escape)) && !p.isVisible(),
      'Escape requests owner dismissal.');
  open();
  for (final size in [
    Vector2(x: 1600, y: 900),
    Vector2(x: 1152, y: 648),
    Vector2(x: 960, y: 640)
  ]) {
    p.resize(Rect2.fromPositionSize(
        Vector2(x: 0, y: 88), Vector2(x: size.x, y: size.y - 88)));
    await _frame(tree);
    final rect = p.getNodeT<Control>('Dialog')!.getGlobalRect();
    _check(
        rect.size.x == 520 &&
            rect.size.y <= size.y - 120 &&
            rect.position.x >= 16 &&
            rect.position.y >= 104,
        'Dialog centered within existing canvas bounds.');
    final scroll = p.getNodeT<ScrollContainer>('Dialog/Content/Scroll')!;
    scroll.setVScroll(100);
    await _frame(tree);
    _check(scroll.getVScroll() >= 0, 'Scroll usable at all supported sizes.');
  }
  final other = create('Independent');
  other.configure(onChosen: (_, __, ___) async {
    obsolete++;
  }, onPlaced: () {
    obsolete++;
  }, onDismissRequested: () {
    obsolete++;
  });
  other.render(_state(), canConfigure: true);
  other.setVisible(true);
  other.open();
  row(ResourceKind.cloudVpn).pressed.emit();
  final otherCompute =
      other.getNodeT<Button>('Dialog/Content/Scroll/Choices/ComputeEngine')!;
  otherCompute.pressed.emit();
  _check(
      row(ResourceKind.cloudVpn).isPressed() &&
          !row(ResourceKind.computeEngine).isPressed() &&
          otherCompute.isPressed(),
      'Independent draft and ButtonGroup.');
  other.detach();
  parent.removeChild(other);
  other.queueFree();
  await _frame(tree);
  for (final failure in [false, true]) {
    configure();
    open();
    row(ResourceKind.computeEngine).pressed.emit();
    held = async.Completer<void>();
    place().pressed.emit();
    parent.removeChild(p);
    p.queueFree();
    await _frame(tree);
    final beforePlaced = placed;
    if (failure) {
      held!.completeError(StateError('Freed pending'));
    } else {
      held!.complete();
    }
    await _frame(tree);
    _check(placed == beforePlaced && obsolete == 0,
        'Free with pending completion safely ignored.');
    if (!failure) {
      p = create('Palette');
    }
  }
}

// A real reducer and real root command path; only acknowledgment delivery is
// held by the fixture. Accepted domain mutations are never rolled back.
class _HeldGrid extends IsomapGridBloc {
  bool hold = false;
  int placements = 0;
  final _queued = <void Function()>[];
  @override
  void add(IsomapGridEvent event) {
    if (event is PlaceResource) {
      placements++;
      // Apply the original intent immediately through the real reducer. Hold
      // only this caller's acknowledgement, never state-stream notifications.
      final forwarded = PlaceResource(event.kind,
          target: event.target, context: event.context);
      super.add(forwarded);
      async.unawaited(forwarded.completed.future.then((result) {
        void deliver() => event.completed.complete(result);
        if (hold) {
          _queued.add(deliver);
        } else {
          deliver();
        }
      }));
    } else {
      super.add(event);
    }
  }

  void release() {
    hold = false;
    final queued = List<void Function()>.of(_queued);
    _queued.clear();
    for (final deliver in queued) {
      deliver();
    }
  }
}

class _NoHttp extends http.BaseClient {
  static int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    throw StateError('Palette integrated HTTP forbidden.');
  }
}

class _Design extends DesignCubit {
  _Design(super.repository, super.grid, {super.resources});
  void project(DesignState value) => emit(value);
}

Future<void> _integrated(SceneTree tree) async {
  final grid = _HeldGrid();
  final repository =
      DesignRepository(baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  final resources = ResourceRepository(
      baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  final design = _Design(repository, grid, resources: resources);
  design.project(const DesignState(
      active: Design(
          id: '33333333-3333-4333-8333-333333333333',
          name: 'Palette integrated')));
  di.sl.registerSingleton<IsomapGridBloc>(grid);
  di.sl.registerSingleton<DesignCubit>(design);
  final parent = tree.getCurrentScene()!;
  final packed = ResourceLoader.singleton.load('res://application_scene.tscn')!
      as PackedScene;
  Node load() {
    final root = packed.instantiate()!;
    parent.addChild(root);
    return root;
  }

  var root = load();
  Button button(String path) => root.getNodeT<Button>(path)!;
  ResourcePalette3D palette() =>
      root.getNodeT<ResourcePalette3D>(Workspace3D.resourceOverlay)!;
  Future<void> open() async {
    button(Workspace3D.speedToggle).pressed.emit();
    await _frame(tree);
    button(Workspace3D.libraryToggle).pressed.emit();
    await _frame(tree);
    _check(palette().isVisible(), 'Real Workspace opens attached palette.');
  }

  void choice(ResourceKind kind) =>
      button('${Workspace3D.catalog}/${resourceVisuals3D[kind]!.buttonName}')
          .pressed
          .emit();
  await _frame(tree);
  grid.add(const TileClicked(_target));
  await _frame(tree);
  await open();
  choice(ResourceKind.computeEngine);
  _check(root.getNodeT<Node>('ResourceRoot')!.getChildCount() == 0,
      'No pre-confirm cube.');
  grid.hold = true;
  button(Workspace3D.resourceConfirm).pressed.emit();
  await _frame(tree);
  _check(
      grid.placements == 1 &&
          grid.state.tiles[_target] == ResourceKind.computeEngine &&
          button(Workspace3D.resourceConfirm).getText() == 'Placing…',
      'Real command applied; acknowledgment held.');
  for (var i = 0; i < 10; i++) {
    button(Workspace3D.resourceConfirm).pressed.emit();
  }
  _check(grid.placements == 1, 'Rapid real-root activation dispatches once.');
  final oldKey = grid.state.resources[_target]!.localKey;
  palette().close();
  palette().open();
  palette().render(grid.state, canConfigure: true);
  choice(ResourceKind.cloudVpn);
  palette().focusInitial();
  final focus = root.getViewport()!.guiGetFocusOwner();
  grid.release();
  await _frame(tree);
  _check(
      palette().isVisible() &&
          button('${Workspace3D.catalog}/CloudVpn').isPressed() &&
          root.getViewport()!.guiGetFocusOwner() == focus &&
          grid.placements == 1,
      'Old acknowledgment cannot close/mutate/focus a fresh session.');
  _check(
      root.getNodeT<Node>('ResourceRoot')!.getChildCount() == 1 &&
          grid.state.resources[_target]!.localKey == oldKey,
      'Accepted old business effect retained exactly once.');
  grid.hold = true;
  button(Workspace3D.resourceConfirm).pressed.emit();
  await _frame(tree);
  _check(
      grid.placements == 2 &&
          grid.state.tiles[_target] == ResourceKind.cloudVpn,
      'Second genuine pending command.');
  parent.removeChild(root);
  root.queueFree();
  await _frame(tree);
  root = load();
  await _frame(tree);
  await open();
  choice(ResourceKind.computeEngine);
  final nextFocus = root.getViewport()!.guiGetFocusOwner();
  grid.release();
  await _frame(tree);
  _check(
      palette().isVisible() &&
          button('${Workspace3D.catalog}/ComputeEngine').isPressed() &&
          root.getViewport()!.guiGetFocusOwner() == nextFocus &&
          grid.placements == 2,
      'Freed root completion cannot dismiss or mutate new root session.');
  _check(
      !grid.isClosed &&
          !design.isClosed &&
          root.getNodeT<Node>('ResourceRoot')!.getChildCount() == 1,
      'Shared services survive; one cube after root replacement.');
  button(Workspace3D.resourceCancel).pressed.emit();
  await _frame(tree);
  grid.add(const TileClicked(_other));
  await _frame(tree);
  await open();
  choice(ResourceKind.cloudStorage);
  button(Workspace3D.resourceConfirm).pressed.emit();
  await _frame(tree);
  _check(
      design.state.configurationDraft?.position == _other &&
          !palette().isVisible() &&
          grid.placements == 2,
      'Cloud Storage modal handoff without placement command.');
  design.cancelResourceConfiguration();
  await _frame(tree);
  _check(!grid.state.resources.containsKey(_other),
      'Storage cancel creates nothing.');
  parent.removeChild(root);
  root.queueFree();
  await _frame(tree);
  await di.sl.unregister<DesignCubit>();
  await di.sl.unregister<IsomapGridBloc>();
  await design.close();
  await grid.close();
  resources.close();
  repository.close();
  _check(_NoHttp.calls == 0, 'Integrated lifecycle never performs HTTP.');
  GD.print(Variant(
      'BLACKSMITH_ISSUE103_INTEGRATED_PASSED commands=2 cubes=1 old_business_effect_retained=true stale_ui=0 shared_services=true storage_handoff=true http=0'));
}
