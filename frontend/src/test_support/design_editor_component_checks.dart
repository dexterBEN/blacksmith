// Real attached editor/native controls, real Cubit, isolated repositories. No DI.
// ignore_for_file: avoid_relative_lib_imports
import 'dart:async' as async;
import 'package:godot_dart/godot_dart.dart';
import 'package:http/http.dart' as http;
import '../godot_dart_scripts.g.dart';
import '../lib/core/di/service_locator.dart' as di;
import '../lib/data/repositories/design_repository.dart';
import '../lib/data/repositories/resource_repository.dart';
import '../lib/domain/bloc/design/design_cubit.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import '../lib/domain/models/design.dart';
import '../lib/domain/models/design_summary.dart';
import '../lib/presentation/editor_3d/design_editor_3d.dart';
import '../lib/presentation/editor_3d/design_toolbar.dart';
import '../lib/presentation/editor_3d/resource_configuration_editor_3d.dart';
import '../lib/presentation/editor_3d/workspace_3d.dart';

const _idA = '11111111-1111-4111-8111-111111111111';
const _idB = '22222222-2222-4222-8222-222222222222';
const _dialog = 'Shade/Dialog';

class _NoHttp extends http.BaseClient {
  static int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    throw StateError('Editor component attempted HTTP.');
  }
}

class _Designs extends DesignRepository {
  _Designs() : super(baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  int creates = 0, lists = 0;
  var creation = async.Completer<Design>();
  @override
  Future<Design> create(String name) {
    creates++;
    return creation.future;
  }

  @override
  Future<List<DesignSummary>> listDesigns() async {
    lists++;
    return const [DesignSummary(id: _idA, name: 'Component Design')];
  }
}

class _Cubit extends DesignCubit {
  _Cubit(super.repository, super.grid, {super.resources});
  int listeners = 0, totalListeners = 0;
  int names = 0, discards = 0, submissions = 0;
  final saves = <String>[];
  void project(DesignState state) => emit(state);
  @override
  async.Stream<DesignState> get stream {
    final source = super.stream;
    return async.Stream<DesignState>.multi((sink) {
      listeners++;
      totalListeners++;
      final subscription =
          source.listen(sink.add, onError: sink.addError, onDone: sink.close);
      sink.onCancel = () async {
        listeners--;
        await subscription.cancel();
      };
    }, isBroadcast: true);
  }

  @override
  void changeName(String value) {
    names++;
    super.changeName(value);
  }

  @override
  void approveDiscard(bool approved) {
    discards++;
    super.approveDiscard(approved);
  }

  @override
  Future<void> submit() {
    submissions++;
    return super.submit();
  }

  // Observe the coordinator intention. Real uncertain-save HTTP semantics and
  // request counts remain covered by the integrated persistence journey.
  @override
  Future<void> save() async {
    saves.add(state.saveUncertain ? 'check' : 'save');
    emit(state.copyWith(status: DesignStatus.saving));
  }
}

class _Toolbar implements DesignToolbarPort {
  final callbacks = <void Function(DesignToolbarIntent)>[];
  DesignToolbarViewState? state;
  int newFocus = 0, openFocus = 0, releases = 0;
  int _generation = 0;
  @override
  void Function() bind(void Function(DesignToolbarIntent) onIntent) {
    final generation = ++_generation;
    callbacks.add(onIntent);
    return () {
      if (generation == _generation) {
        _generation++;
        releases++;
      }
    };
  }

  @override
  void render(DesignToolbarViewState value) => state = value;
  @override
  void focusNew() => newFocus++;
  @override
  void focusOpen() => openFocus++;
}

void main() {
  populateScriptResolver();
  GD.print(Variant('BLACKSMITH_DESIGN_EDITOR_COMPONENT_READY'));
  if (Engine.singleton.isEditorHint()) return;
  async.Timer.run(() async {
    final tree = Engine.singleton.getMainLoop()! as SceneTree;
    final clipboard = DisplayServer.singleton.clipboardGet();
    try {
      while (tree.getCurrentScene() == null) {
        await _frame(tree);
      }
      tree.getRoot()!
        ..setFlag(WindowFlags.flagMousePassthrough, true)
        ..setFlag(WindowFlags.flagNoFocus, true)
        ..setContentScaleMode(WindowContentScaleMode.disabled)
        ..setContentScaleSize(Vector2i.fromXY(0, 0));
      tree.getCurrentScene()!.getViewport()!
        ..setDisableInput(false)
        ..call('notify_mouse_entered');
      _noDi();
      await _run(tree, clipboard);
      await _staged(tree);
      _noDi();
      _check(_NoHttp.calls == 0, 'No component HTTP request.');
      DisplayServer.singleton.clipboardSet(clipboard);
      GD.print(Variant('BLACKSMITH_ISSUE101_COMPONENT_PASSED no_di=true http=0 '
          'typed=true silent_projection=true current_id=true check_save=true '
          'native_intents_once=true listeners=1 reentries=3 rebind=true '
          'stale_callbacks=true pending_reload=true focus=true sizes=3'));
      tree.quit();
    } catch (e, stack) {
      DisplayServer.singleton.clipboardSet(clipboard);
      GD.print(Variant('BLACKSMITH_ISSUE101_COMPONENT_FAILED $e\n$stack'));
      tree.quit(exitCode: 1);
    }
  });
}

Future<void> _staged(SceneTree tree) async {
  final parent = Node();
  tree.getCurrentScene()!.addChild(parent);
  PackedScene scene(String name) =>
      ResourceLoader.singleton.load('res://scenes/isometric_3d/$name.tscn')!
          as PackedScene;
  final editor = scene('design_controls').instantiate()!.as<DesignEditor3D>()!;
  final configuration = scene('resource_configuration_controls')
      .instantiate()!
      .as<ResourceConfigurationEditor3D>()!;
  final toolbar = _Toolbar();
  var notifications = 0;
  editor.configure(
      toolbar: toolbar,
      configuration: configuration,
      onModalChanged: (_) => notifications++);
  _check(notifications == 0, 'Pre-entry configuration publishes nothing.');
  parent.addChild(editor);
  _check(notifications == 0 && toolbar.state == null,
      'Editor waits for the injected sibling before binding or projecting.');
  parent.addChild(configuration);
  await _frame(tree);
  _check(
      notifications == 1 &&
          toolbar.state != null &&
          !editor.isOpen &&
          !toolbar.state!.newEnabled,
      'Staged configuration activates once after both native scenes are ready.');
  editor.detach();
  editor.detach();
  parent.queueFree();
  await _frame(tree);
}

void _noDi() => _check(
    !di.sl.isRegistered<DesignCubit>() && !di.sl.isRegistered<IsomapGridBloc>(),
    'No application service resolution/registration.');
void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}

Future<void> _frame(SceneTree tree) async {
  await tree.processFrame.asFuture(tree);
  await tree.processFrame.asFuture(tree);
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 100; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 250));
  }
  throw StateError('Editor component transition timed out.');
}

Future<void> _click(SceneTree tree, Control target) async {
  final viewport = target.getViewport()!;
  final point = target.getGlobalRect().getCenter();
  viewport.pushInput(InputEventMouseMotion()..setPosition(point),
      inLocalCoords: true);
  for (final pressed in [true, false]) {
    viewport.pushInput(
        InputEventMouseButton()
          ..setPosition(point)
          ..setGlobalPosition(point)
          ..setButtonIndex(MouseButton.left)
          ..setPressed(pressed),
        inLocalCoords: true);
    await _frame(tree);
  }
}

Future<void> _run(SceneTree tree, String clipboard) async {
  final root = Node();
  tree.getCurrentScene()!.addChild(root);
  final layer = CanvasLayer()
    ..setName('DesignLayer')
    ..setLayer(2);
  final workspaceLayer = CanvasLayer()..setName('WorkspaceLayer');
  root.addChild(layer);
  root.addChild(workspaceLayer);
  PackedScene scene(String name) =>
      ResourceLoader.singleton.load('res://scenes/isometric_3d/$name.tscn')!
          as PackedScene;
  final packed = scene('design_controls');
  DesignEditor3D instantiate() {
    final editor = packed.instantiate()!.as<DesignEditor3D>()!;
    layer.addChild(editor);
    _check(identical(layer.getNodeT<DesignEditor3D>('DesignControls'), editor),
        'Attached script resolves as a typed native object.');
    return editor;
  }

  var editor = instantiate();
  workspaceLayer.addChild(scene('workspace_controls').instantiate()!);
  final nativeToolbar =
      WorkspaceDesignToolbar(root.getNodeT<Control>(Workspace3D.root)!);
  final configuration = scene('resource_configuration_controls')
      .instantiate()!
      .as<ResourceConfigurationEditor3D>()!;
  layer.addChild(configuration);
  Button action(String name) =>
      root.getNodeT<Button>('${Workspace3D.header}/Rows/Actions/$name')!;
  Button button(String name) => editor.getNodeT<Button>('$_dialog/$name')!;
  LineEdit name() => editor.getNodeT<LineEdit>('$_dialog/Name')!;
  CheckButton discard() => editor.getNodeT<CheckButton>('$_dialog/Discard')!;
  _check(!editor.isOpen && !editor.getNodeT<Control>('Shade')!.isVisible(),
      'Unconfigured scene is safe and inactive.');
  var oldModal = 0, newModal = 0;
  final empty = _Toolbar();
  editor.configure(toolbar: empty, onModalChanged: (_) => oldModal++);
  _check(
      !empty.state!.newEnabled &&
          !empty.state!.openEnabled &&
          empty.state!.creationUnavailableReason!.contains('isolated preview'),
      'Nullable Cubit preview is explicitly unavailable.');
  empty.callbacks.single(DesignToolbarIntent.newDesign);
  _check(DisplayServer.singleton.clipboardGet() == clipboard,
      'Initialization and projection do not mutate the clipboard.');
  editor.configure(
      toolbar: nativeToolbar,
      configuration: configuration,
      onModalChanged: (_) => oldModal++);
  _check(
      action('NewDesign').isDisabled() &&
          action('NewDesign').getTooltipText().contains('isolated preview'),
      'Native toolbar shows the nullable-Cubit preview feedback.');
  final grid = IsomapGridBloc.local();
  final repository = _Designs();
  final resources = ResourceRepository(
      baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  final a = _Cubit(repository, grid, resources: resources);
  final b = _Cubit(repository, grid, resources: resources);
  // An editor can render safely without any toolbar or sibling binding.
  editor.configure(cubit: a, onModalChanged: (_) => oldModal++);
  _check(a.listeners == 1 && a.names == 0 && a.submissions == 0,
      'One subscription, zero commands from initial projection.');
  final notifications = <int, int>{};
  void configure(_Cubit cubit, {DesignToolbarPort? toolbar}) {
    final ownerId = editor.getInstanceId();
    editor.configure(
        cubit: cubit,
        toolbar: toolbar ?? nativeToolbar,
        configuration: configuration,
        onModalChanged: (_) {
          newModal++;
          notifications.update(ownerId, (n) => n + 1, ifAbsent: () => 1);
        });
  }

  configure(a);
  configure(a);
  await _frame(tree);
  _check(a.listeners == 1 && layer.getChildCount() == 2,
      'Repeated configure neither duplicates subscription nor sibling.');
  _check(
      !action('NewDesign').isDisabled() &&
          !action('NewDesign').getTooltipText().contains('isolated preview'),
      'Live binding restores the original creation tooltip.');
  a.project(const DesignState(
      dialogOpen: true,
      name: 'Projected name',
      requiresDiscard: true,
      discardApproved: true));
  await _frame(tree);
  _check(
      a.names == 0 &&
          a.discards == 0 &&
          a.submissions == 0 &&
          name().getText() == 'Projected name' &&
          discard().isPressed(),
      'Name/discard projection is silent, including after native frames.');
  a.project(const DesignState());
  await _frame(tree);
  _check(action('NewDesign').hasFocus(), 'Closing restores native New focus.');
  await _click(tree, action('NewDesign'));
  _check(a.state.dialogOpen && name().hasFocus(),
      'Native New opens once and focuses the local name control.');
  name().textSubmitted.emit('');
  button('Create').pressed.emit();
  _check(a.submissions == 0 && repository.creates == 0,
      'Invalid keyboard/button submissions do not dispatch.');
  // Enter actual native text, rather than invoking the presentation callback.
  name().grabFocus();
  name().selectAll();
  name().getViewport()!.pushInput(
      InputEventKey()
        ..setUnicode(65)
        ..setKeycode(Key.a)
        ..setPressed(true),
      inLocalCoords: true);
  name().getViewport()!.pushInput(
      InputEventKey()
        ..setUnicode(65)
        ..setKeycode(Key.a)
        ..setPressed(false),
      inLocalCoords: true);
  await _frame(tree);
  _check(a.names == 1 && a.state.name == 'A',
      'Native text change dispatches once.');
  a.project(a.state.copyWith(requiresDiscard: true));
  await _frame(tree);
  await _click(tree, discard());
  _check(a.discards == 1 && a.state.discardApproved,
      'Native discard click dispatches once.');
  name().textSubmitted.emit(name().getText());
  name().textSubmitted.emit(name().getText());
  button('Create').pressed.emit();
  _check(a.state.pending && a.submissions == 1 && repository.creates == 1,
      'Rapid Enter/Create transmits exactly one creation.');
  name().textChanged.emit('Must be ignored');
  discard().toggled.emit(false);
  button('Cancel').pressed.emit();
  _check(a.names == 1 && a.discards == 1 && a.state.pending,
      'Pending edits/cancel cannot dispatch before stream delivery.');
  repository.creation.complete(const Design(id: _idA, name: 'A'));
  await _until(() => !a.state.pending && a.state.active != null);
  await _frame(tree);
  await _click(tree, action('OpenDesign'));
  await _until(() =>
      repository.lists == 1 &&
      editor.getNodeT<Control>('DesignBrowser')!.isVisible());
  await _click(tree,
      editor.getNodeT<Button>('DesignBrowser/Dialog/Content/Footer/Cancel')!);
  await _frame(tree);
  _check(!a.state.dialogOpen && action('OpenDesign').hasFocus(),
      'Browser intention and native Open focus restoration are preserved.');
  a.project(
      const DesignState(active: Design(id: _idA, name: 'A'), canSave: true));
  await _frame(tree);
  // Change identity before any stream projection; the label still shows A.
  a.project(
      const DesignState(active: Design(id: _idB, name: 'B'), canSave: true));
  action('CopyDesignId').pressed.emit();
  _check(DisplayServer.singleton.clipboardGet() == _idB,
      'Copy uses the live ID rather than the previous toolbar projection.');
  action('SaveDesign').pressed.emit();
  action('SaveDesign').pressed.emit();
  _check(a.saves.length == 1 && a.saves.single == 'save',
      'Native Save delivers once; the live pending guard stops rapid replay.');
  a.project(const DesignState(
      active: Design(id: _idB, name: 'B'), canSave: true, saveUncertain: true));
  await _frame(tree);
  _check(action('SaveDesign').getText() == 'Check Save',
      'Check Save label retained.');
  await _click(tree, action('SaveDesign'));
  _check(a.saves.length == 2 && a.saves.last == 'check',
      'Check Save routes through the same Cubit command.');
  a.project(const DesignState());
  await _frame(tree);
  final retained = _Toolbar();
  configure(a, toolbar: retained);
  final stale = retained.callbacks.last;
  final beforeOldOwner = oldModal;
  a.project(const DesignState(dialogOpen: true, name: 'Queued A'));
  configure(b, toolbar: retained);
  stale(DesignToolbarIntent.newDesign);
  await _frame(tree);
  _check(
      a.listeners == 0 &&
          b.listeners == 1 &&
          !b.state.dialogOpen &&
          retained.state!.activeText.startsWith('No active Design') &&
          oldModal == beforeOldOwner,
      'Rebinding invalidates old intentions and queued emissions; Cubit A stays open.');
  _check(!a.isClosed && !grid.isClosed, 'Shared services survive rebind.');
  var callbackCount = newModal;
  editor.detach();
  editor.detach();
  b.project(const DesignState(dialogOpen: true, name: 'Detached B'));
  retained.callbacks.last(DesignToolbarIntent.copyId);
  await _frame(tree);
  _check(
      b.listeners == 0 &&
          newModal == callbackCount &&
          !configuration.isOpen &&
          !editor.isOpen,
      'Double detach releases callbacks, stream, modal and sibling presentation.');
  for (var cycle = 0; cycle < 3; cycle++) {
    layer.removeChild(editor);
    layer.addChild(editor); // ready is not requested a second time.
    _check(
        !editor.isOpen, 'Re-entry alone does not resurrect a previous owner.');
    b.project(const DesignState());
    configure(b);
    configure(b);
    await _frame(tree);
    await _click(tree, action('NewDesign'));
    final changes = b.names;
    name()
      ..setText('Cycle $cycle')
      ..textChanged.emit('Cycle $cycle');
    _check(
        b.names == changes + 1 &&
            b.listeners == 1 &&
            layer.getChildCount() == 2,
        'Re-entry keeps one native signal/subscription and the original sibling.');
    await _click(tree, button('Cancel'));
    editor.detach();
  }
  configure(b);
  for (final size in [(1600, 900), (1152, 648), (960, 640)]) {
    tree.getRoot()!.setSize(Vector2i.fromXY(size.$1, size.$2));
    await _until(() => root.getViewport()!.getVisibleRect().size.x == size.$1);
    editor.resize(Vector2(x: size.$1.toDouble(), y: size.$2.toDouble()));
    final rect = editor.getNodeT<Control>(_dialog)!.getGlobalRect();
    _check(
        rect.size.x == 520 &&
            rect.size.y == 300 &&
            (rect.getCenter() -
                        root.getViewport()!.getVisibleRect().getCenter())
                    .length <
                1,
        'Live resize retains the New Design dimensions and centering.');
  }
  tree.getRoot()!.setSize(Vector2i.fromXY(1152, 648));
  await _frame(tree);
  repository.creation = async.Completer<Design>();
  await _click(tree, action('NewDesign'));
  name()
    ..setText('Delayed Design')
    ..textChanged.emit('Delayed Design');
  button('Create').pressed.emit();
  _check(b.state.pending && repository.creates == 2,
      'Start one shared delayed request.');
  callbackCount = newModal;
  final old = editor;
  final oldId = old.getInstanceId();
  final oldNotifications = notifications[oldId];
  layer.removeChild(old);
  old.queueFree();
  await _frame(tree);
  _check(!GD.isInstanceIdValid(oldId) && !b.isClosed && b.state.pending,
      'Freeing the editor neither closes the shared Cubit nor cancels its request.');
  editor = instantiate();
  configure(b);
  await _frame(tree);
  _check(
      editor.isOpen &&
          !name().isEditable() &&
          button('Create').isDisabled() &&
          layer.getChildCount() == 2 &&
          b.listeners == 1,
      'Reloaded attached scene immediately reflects the pending shared operation.');
  final afterNewConfiguration = newModal;
  old.resize(Vector2(x: 960, y: 640));
  _check(
      !old.handleInput(InputEventKey()
        ..setKeycode(Key.escape)
        ..setPressed(true)),
      'Late methods on a freed wrapper are harmless.');
  repository.creation.complete(const Design(id: _idB, name: 'Delayed Design'));
  await _until(() => !b.state.pending && b.state.active?.id == _idB);
  await _frame(tree);
  _check(
      newModal > afterNewConfiguration &&
          callbackCount < newModal &&
          root
              .getNodeT<Label>(Workspace3D.status)!
              .getText()
              .startsWith('Delayed Design'),
      'The replacement scene receives the result and projects the live identity.');
  _check(oldModal == beforeOldOwner && a.listeners == 0 && b.listeners == 1,
      'No obsolete owner was notified.');
  _check(notifications[oldId] == oldNotifications,
      'Freed physical editor receives no delayed request notifications.');
  final submitted = b.submissions;
  final saves = b.saves.length;
  DisplayServer.singleton.clipboardSet('closed-cubit-guard');
  await b.close();
  action('NewDesign').pressed.emit();
  action('SaveDesign').pressed.emit();
  action('CopyDesignId').pressed.emit();
  _check(
      b.submissions == submitted &&
          b.saves.length == saves &&
          DisplayServer.singleton.clipboardGet() == 'closed-cubit-guard',
      'Even still-enabled native controls cannot command a closed Cubit.');
  editor.detach();
  nativeToolbar.dispose();
  root.queueFree();
  await _frame(tree);
  await a.close();
  await grid.close();
  repository.close();
  resources.close();
}
