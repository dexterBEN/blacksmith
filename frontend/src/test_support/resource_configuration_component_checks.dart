// Production component and coordinator boundaries, without application DI/HTTP.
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
import '../lib/domain/models/grid_position.dart';
import '../lib/domain/models/placed_resource.dart';
import '../lib/domain/models/resource_configuration_draft.dart';
import '../lib/domain/models/resource_kind.dart';
import '../lib/domain/models/storage_deployment.dart';
import '../lib/presentation/editor_3d/design_editor_3d.dart';
import '../lib/presentation/editor_3d/workspace_3d.dart';
import '../lib/presentation/editor_3d/resource_configuration_editor_3d.dart';

const _path = 'Shade/Dialog';
const _text =
    '{"schemaVersion":1,"configuration":{"projectId":"blacksmith-fixture","bucketName":"blacksmith-component","location":"europe-west9"}}';
const _resource = PlacedResource(
    localKey: '11111111-1111-4111-8111-111111111111',
    kind: ResourceKind.cloudStorage);
const _capabilities = ConfigurationCapabilities(
    deploymentEnabled: true,
    validDeploymentTarget: true,
    deploymentReview: 'Reviewed fixture target');
ResourceConfigurationDraft _draft(
        {String text = _text,
        bool consent = false,
        bool uncertain = false,
        bool command = false,
        String? error,
        PlacedResource resource = _resource}) =>
    ResourceConfigurationDraft(
        designId: '22222222-2222-4222-8222-222222222222',
        position: const GridPos(2, 3),
        resource: resource,
        text: text,
        consent: consent,
        uncertain: uncertain,
        deploymentCommand: command,
        error: error);
DesignState _state(ResourceConfigurationDraft? draft, {bool pending = false}) =>
    DesignState(
        configurationDraft: draft,
        status: pending ? DesignStatus.saving : DesignStatus.editing);

void main() {
  populateScriptResolver();
  GD.print(Variant('BLACKSMITH_CONFIGURATION_COMPONENT_READY'));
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
      _noDi();
      await _component(tree);
      await _coordinator(tree);
      _noDi();
      GD.print(Variant(
          'BLACKSMITH_ISSUE99_COMPONENT_PASSED no_di=true http=0 native_input=true '
          'projection_silent=true intents_once=true reentries=3 recreate=true late_calls=true '
          'stale_draft=true stale_command=true live_pending=true rapid_text=true sizes=3'));
      tree.quit();
    } catch (e, stack) {
      GD.print(Variant('BLACKSMITH_ISSUE99_COMPONENT_FAILED $e\n$stack'));
      tree.quit(exitCode: 1);
    }
  });
}

void _noDi() => _check(
    !di.sl.isRegistered<DesignCubit>() && !di.sl.isRegistered<IsomapGridBloc>(),
    'No application services registered.');
Future<void> _frame(SceneTree tree) async {
  await tree.processFrame.asFuture(tree);
  await tree.processFrame.asFuture(tree);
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

Future<void> _component(SceneTree tree) async {
  final parent = tree.getCurrentScene()!;
  final packed = ResourceLoader.singleton.load(
          'res://scenes/isometric_3d/resource_configuration_controls.tscn')!
      as PackedScene;
  ResourceConfigurationEditor3D instantiate() {
    final value = packed.instantiate()!.as<ResourceConfigurationEditor3D>()!;
    value.render(_state(_draft()), _capabilities);
    value.resize(Vector2(x: 960, y: 640));
    parent.addChild(value);
    _check(
        identical(
            parent.getNodeT<ResourceConfigurationEditor3D>(
                'ConfigurationControls'),
            value),
        'Dynamic native instance retrieved by typed path.');
    return value;
  }

  var component = instantiate();
  Button button(String name) => component.getNodeT<Button>('$_path/$name')!;
  TextEdit editor() => component.getNodeT<TextEdit>('$_path/Json')!;
  CheckButton consent() => component.getNodeT<CheckButton>('$_path/Consent')!;
  final calls = <String, int>{};
  var obsolete = 0;
  void record(String name) =>
      calls.update(name, (value) => value + 1, ifAbsent: () => 1);
  void configure({bool old = false}) {
    void deliver(String name) {
      if (old) {
        obsolete++;
      } else {
        record(name);
      }
    }

    component.configure(
        onTextChanged: (_) => deliver('text'),
        onConsentChanged: (_) => deliver('consent'),
        onSaveRequested: () => deliver('save'),
        onDeployRequested: () => deliver('deploy'),
        onCancelRequested: () => deliver('cancel'));
  }

  final escape = InputEventKey()
    ..setKeycode(Key.escape)
    ..setPressed(true);
  component.render(_state(_draft()), _capabilities);
  button('Save').pressed.emit();
  _check(!component.isOpen && calls.isEmpty && !component.handleInput(escape),
      'Unconfigured scene is inert.');
  configure(old: true);
  configure();
  configure();
  component.render(_state(_draft()), _capabilities);
  component.resize(Vector2(x: 1152, y: 648));
  await _frame(tree);
  _check(
      component.isOpen && editor().hasFocus() && calls.isEmpty && obsolete == 0,
      'First projection focuses text without emitting intent.');
  _check(button('Deploy').isDisabled() && !consent().isPressed(),
      'Initial consent is unchecked.');
  await _click(tree, button('Save'));
  _check(calls['save'] == 1, 'Actual native Save click delivers exactly once.');
  await _click(tree, consent());
  _check(calls['consent'] == 1,
      'Actual native consent toggle delivers exactly once.');
  editor().grabFocus();
  for (final pressed in [true, false]) {
    editor().getViewport()!.pushInput(
        InputEventKey()
          ..setKeycode(Key.a)
          ..setUnicode(97)
          ..setPressed(pressed),
        inLocalCoords: true);
    await _frame(tree);
  }
  _check(calls['text'] == 1, 'Actual native typing delivers one edit.');
  final beforeProjection = Map<String, int>.of(calls);
  final longText =
      List.generate(90, (i) => 'line $i — long JSON fixture').join('\n');
  component.render(
      _state(_draft(text: longText, consent: true)), _capabilities);
  await _frame(tree);
  editor()
    ..grabFocus()
    ..setCaretLine(50)
    ..setCaretColumn(4)
    ..select(48, 1, 50, 4)
    ..setVScroll(45);
  await _frame(tree);
  final scroll = editor().getVScroll();
  final selected = editor().getSelectedText();
  final line = editor().getCaretLine(), column = editor().getCaretColumn();
  component.render(
      _state(
          _draft(text: longText, consent: true, error: 'Unrelated feedback')),
      _capabilities);
  component.resize(Vector2(x: 1152, y: 648));
  await _frame(tree);
  _check(
      editor().getCaretLine() == line &&
          editor().getCaretColumn() == column &&
          editor().getSelectedText() == selected &&
          editor().getVScroll() == scroll &&
          editor().hasFocus(),
      'Unchanged text preserves caret, selection, scroll and current focus.');
  // Native TextEdit deliberately deselects on focus loss. Measure selection
  // preservation while it owns focus, and absence of focus stealing separately.
  button('Save').grabFocus();
  await _frame(tree);
  component.render(
      _state(_draft(text: longText, consent: true, error: 'More feedback')),
      _capabilities);
  await _frame(tree);
  _check(button('Save').hasFocus(),
      'Unrelated projection does not steal focus from another native control.');
  _check(_same(calls, beforeProjection),
      'Repeated programmatic projection remains silent after native frames.');
  await _click(tree, button('Deploy'));
  _check(calls['deploy'] == 1, 'Actual approved Deploy click delivers once.');
  button('Cancel').pressed.emit();
  button('Close').pressed.emit();
  _check(component.handleInput(escape) && calls['cancel'] == 3,
      'Cancel, Close and delegated Escape share one intent each.');
  final pendingCalls = Map<String, int>.of(calls);
  component.render(_state(_draft(consent: true), pending: true), _capabilities);
  await _frame(tree);
  await _click(tree, button('Save'));
  await _click(tree, button('Deploy'));
  for (final name in ['Save', 'Deploy', 'Cancel', 'Close']) {
    button(name).pressed.emit();
  }
  consent().toggled.emit(true);
  editor().textChanged.emit();
  _check(component.handleInput(escape) && _same(calls, pendingCalls),
      'Pending native clicks/signals and Escape cannot dispatch commands.');
  _check(!editor().isEditable() && button('Save').getText() == 'Please wait…',
      'Pending presentation retained.');
  component.render(_state(_draft(uncertain: true)), _capabilities);
  _check(
      button('Save').getText() == 'Check Save' &&
          !editor().isEditable() &&
          consent().isDisabled(),
      'Uncertain Save has read-only recovery presentation.');
  component.render(_state(_draft(command: true, uncertain: true)),
      const ConfigurationCapabilities(checksDeployment: true));
  _check(
      button('Deploy').getText() == 'Check deployment' &&
          !button('Deploy').isDisabled(),
      'Recovery can check without new consent.');
  component.render(
      _state(_draft()),
      const ConfigurationCapabilities(
          retriesDeployment: true,
          deploymentEnabled: true,
          validDeploymentTarget: true));
  _check(
      button('Deploy').getText() == 'Retry deployment' &&
          button('Deploy').isDisabled(),
      'Retry still requires consent.');
  for (final size in [
    Vector2i.fromXY(1600, 900),
    Vector2i.fromXY(1152, 648),
    Vector2i.fromXY(960, 640)
  ]) {
    tree.getRoot()!
      ..setSize(size)
      ..setContentScaleMode(WindowContentScaleMode.viewport)
      ..setContentScaleSize(size);
    component.render(
        _state(_draft(
            text: longText,
            error: List.filled(20, 'Long feedback.').join('\n'))),
        _capabilities);
    component.resize(Vector2(x: size.x.toDouble(), y: size.y.toDouble()));
    await _frame(tree);
    final bounds = component.getNodeT<Control>(_path)!.getGlobalRect();
    _check(
        bounds.position.x >= 0 &&
            bounds.position.y >= 0 &&
            bounds.end.x <= size.x &&
            bounds.end.y <= size.y &&
            editor().getSize().y > 100,
        'Usable centered dialog at ${size.x} × ${size.y}.');
    for (final name in ['Save', 'Deploy', 'Cancel']) {
      final rect = button(name).getGlobalRect();
      _check(rect.position.y >= bounds.position.y && rect.end.y <= bounds.end.y,
          'Essential footer remains within dialog.');
    }
    final feedback =
        component.getNodeT<ScrollContainer>('$_path/FeedbackScroll')!;
    feedback.setVScroll(100);
    await _frame(tree);
    _check(feedback.getVScroll() > 0, 'Long feedback remains scrollable.');
  }
  component.render(const DesignState(), _capabilities);
  final hiddenCalls = Map<String, int>.of(calls);
  button('Save').pressed.emit();
  consent().toggled.emit(true);
  editor().textChanged.emit();
  _check(
      !component.isOpen &&
          !component.handleInput(escape) &&
          _same(calls, hiddenCalls),
      'Hidden dialog does not consume input or dispatch.');
  component.render(_state(_draft()), _capabilities);
  _check(editor().hasFocus(), 'Reopening focuses the editor.');
  for (var cycle = 0; cycle < 3; cycle++) {
    final id = component.getInstanceId();
    final old = Map<String, int>.of(calls);
    final save = button('Save');
    parent.removeChild(component);
    save.pressed.emit();
    component.render(_state(_draft()), _capabilities);
    component.resize(Vector2(x: 960, y: 640));
    _check(!component.handleInput(escape), 'Removed instance ignores input.');
    parent.addChild(component);
    save.pressed.emit();
    _check(!component.isOpen && _same(calls, old),
        'Reinserted instance requires a fresh owner.');
    configure(old: true);
    configure();
    component.render(_state(_draft()), _capabilities);
    component.resize(Vector2(x: 960, y: 640));
    save.pressed.emit();
    _check(
        component.getInstanceId() == id &&
            calls['save'] == (old['save'] ?? 0) + 1 &&
            obsolete == 0,
        'Same instance reconnects once without ready repeating.');
  }
  final oldId = component.getInstanceId();
  final oldComponent = component;
  component.detach();
  component.queueFree();
  await _frame(tree);
  _check(!GD.isInstanceIdValid(oldId), 'Old native instance is freed.');
  oldComponent.render(_state(_draft()), _capabilities);
  oldComponent.resize(Vector2(x: 960, y: 640));
  _check(!oldComponent.handleInput(escape), 'Late calls avoid freed controls.');
  component = instantiate();
  configure();
  component.render(_state(_draft()), _capabilities);
  final count = calls['save']!;
  button('Save').pressed.emit();
  _check(calls['save'] == count + 1 && obsolete == 0,
      'Recreated component uses fresh callbacks.');
  component.detach();
  component.queueFree();
  await _frame(tree);
}

class _NoHttp extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      throw StateError('Component/coordinator test attempted HTTP.');
}

class _Resources extends ResourceRepository {
  _Resources() : super(baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  bool enabled = true;
  @override
  bool get deploymentEnabled => enabled;
}

class _Cubit extends DesignCubit {
  _Cubit(super.repository, super.grid, {super.resources});
  final commands = <String>[];
  void project(DesignState value) => emit(value);
  @override
  Future<void> saveResourceConfiguration() async {
    commands.add('save');
  }

  @override
  Future<void> deployResourceConfiguration({bool metadataOnly = false}) async {
    commands.add(checksDeployment ? 'check' : 'deploy');
  }
}

Future<void> _coordinator(SceneTree tree) async {
  final root = Node();
  tree.getCurrentScene()!.addChild(root);
  final designLayer = CanvasLayer()
    ..setName('DesignLayer')
    ..setLayer(2);
  root.addChild(designLayer);
  final workspaceLayer = CanvasLayer()..setName('WorkspaceLayer');
  root.addChild(workspaceLayer);
  PackedScene scene(String name) =>
      ResourceLoader.singleton.load('res://scenes/isometric_3d/$name.tscn')!
          as PackedScene;
  designLayer.addChild(scene('design_controls').instantiate()!);
  workspaceLayer.addChild(scene('workspace_controls').instantiate()!);
  final grid = IsomapGridBloc();
  final repository =
      DesignRepository(baseUrl: 'http://forbidden.invalid', client: _NoHttp());
  final resources = _Resources();
  final cubit = _Cubit(repository, grid, resources: resources);
  final coordinator =
      root.getNodeT<DesignEditor3D>('DesignLayer/DesignControls')!;
  designLayer.addChild(scene('resource_configuration_controls').instantiate()!);
  final component = root.getNodeT<ResourceConfigurationEditor3D>(
      'DesignLayer/ConfigurationControls')!;
  final toolbar =
      WorkspaceDesignToolbar(root.getNodeT<Control>(Workspace3D.root)!);
  coordinator.configure(
      cubit: cubit,
      toolbar: toolbar,
      configuration: component,
      onModalChanged: (_) {});
  Button button(String name) => component.getNodeT<Button>('$_path/$name')!;
  final editor = component.getNodeT<TextEdit>('$_path/Json')!;
  _check(
      designLayer.getChildCount() == 2 &&
          designLayer.getChild(1)!.getInstanceId() == component.getInstanceId(),
      'Exactly one dynamic configuration instance follows DesignControls.');
  final first = _draft(consent: true);
  cubit.project(_state(first));
  await _frame(tree);
  resources.enabled = false;
  button('Deploy').pressed.emit();
  _check(cubit.commands.isEmpty && button('Deploy').isDisabled(),
      'Changed live capabilities deny dispatch even for the same draft object.');
  resources.enabled = true;
  cubit.project(
      _state(first).copyWith(persistenceMessage: 'Capabilities restored'));
  await _frame(tree);
  cubit.project(const DesignState());
  cubit.project(_state(_draft(consent: true)));
  button('Save').pressed.emit();
  _check(cubit.commands.isEmpty && component.isOpen,
      'Close/reopen with equal draft values still rejects the obsolete session.');
  final replacement = _draft(text: '$_text ');
  cubit.project(_state(replacement)); // deliberately before stream projection
  button('Save').pressed.emit();
  _check(cubit.commands.isEmpty && editor.getText() == replacement.text,
      'Stale Save for another draft is denied and current state reprojected.');
  editor.setText('$_text  ');
  editor.textChanged.emit();
  editor.setText('$_text   ');
  editor.textChanged.emit();
  _check(
      cubit.state.configurationDraft!.text == '$_text   ' &&
          !cubit.state.configurationDraft!.consent,
      'Rapid edits use current draft and invalidate consent.');
  cubit.project(_state(_draft(consent: true)));
  await _frame(tree);
  cubit.project(_state(_draft(consent: true), pending: true));
  button('Deploy').pressed.emit();
  button('Save').pressed.emit();
  button('Cancel').pressed.emit();
  _check(
      cubit.commands.isEmpty &&
          cubit.state.pending &&
          cubit.state.configurationDraft != null,
      'Live pending state denies duplicate operations and cancellation before projection.');
  cubit.project(_state(_draft(consent: true)));
  await _frame(tree);
  final config = resources.parseConfiguration(_text);
  final deployed = PlacedResource(
      localKey: _resource.localKey,
      kind: _resource.kind,
      configuration: config,
      deployment: StorageDeployment(
          id: '33333333-3333-4333-8333-333333333333',
          resourceId: _resource.localKey,
          designId: first.designId,
          resourceRevision: 1,
          projectId: 'blacksmith-fixture',
          bucketName: 'blacksmith-component',
          location: 'europe-west9',
          status: 'unknown',
          code: 'outcome_unknown',
          ownershipVerified: false));
  cubit.project(
      _state(_draft(resource: deployed, command: true, uncertain: true)));
  button('Deploy').pressed.emit();
  _check(
      cubit.commands.isEmpty &&
          button('Deploy').getText() == 'Check deployment',
      'Old Deploy intention cannot become a recovery command.');
  button('Deploy').pressed.emit();
  _check(cubit.commands.length == 1 && cubit.commands.single == 'check',
      'Fresh explicitly requested Check dispatches the live recovery path.');
  cubit.project(_state(_draft(command: true, uncertain: true)));
  await _frame(tree);
  cubit.project(_state(_draft()));
  button('Save').pressed.emit();
  _check(
      cubit.commands.length == 1 &&
          button('Save').getText() == 'Save configuration',
      'Old Check Save cannot silently become a write.');
  button('Save').pressed.emit();
  _check(cubit.commands.length == 2 && cubit.commands.last == 'save',
      'Fresh Save dispatch remains functional.');
  coordinator.dispose();
  toolbar.dispose();
  final before = cubit.commands.length;
  cubit.project(_state(_draft(consent: true)));
  button('Save').pressed.emit();
  await _frame(tree);
  _check(
      !component.isOpen &&
          cubit.commands.length == before &&
          !cubit.isClosed &&
          !grid.isClosed,
      'Disposed coordinator detaches view without closing shared services.');
  root.queueFree();
  await _frame(tree);
  component.render(_state(_draft()), _capabilities);
  component.resize(Vector2(x: 960, y: 640));
  await cubit.close();
  await grid.close();
  repository.close();
  resources.close();
}

bool _same(Map<String, int> a, Map<String, int> b) =>
    a.length == b.length &&
    a.entries.every((entry) => b[entry.key] == entry.value);
void _check(bool condition, String message) {
  if (!condition) throw StateError(message);
}
