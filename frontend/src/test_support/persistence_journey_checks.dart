// Match the production resolver's file-URI identities.
// ignore_for_file: avoid_relative_lib_imports
import 'dart:async' as async;
import 'dart:convert';
import 'dart:io';
import 'package:godot_dart/godot_dart.dart';
import 'workspace_test_input.dart';
import '../lib/presentation/editor_3d/design_browser_3d.dart';
import '../lib/presentation/editor_3d/design_editor_3d.dart';
import '../lib/presentation/editor_3d/resource_configuration_editor_3d.dart';
import 'package:http/http.dart' as http;
import '../lib/core/di/service_locator.dart' as di;
import '../lib/data/repositories/cloud_storage_repository.dart';
import '../lib/data/repositories/design_repository.dart';
import '../lib/data/repositories/resource_repository.dart';
import '../lib/data/services/cloud_services_api.dart';
import '../lib/domain/bloc/design/design_cubit.dart';
import '../lib/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import '../lib/domain/models/grid_position.dart';
import '../lib/domain/models/resource_kind.dart';
import '../lib/domain/models/resource_configuration.dart';
import '../lib/presentation/editor_3d/grid_layout.dart';
import '../lib/presentation/editor_3d/resource_visuals_3d.dart';
import '../lib/presentation/editor_3d/workspace_3d.dart';
import 'isometric_3d_framing_checks.dart';

final _base = Uri.parse(Platform.environment['BLACKSMITH_BACKEND_URL']!);
final _output = Platform.environment['BLACKSMITH_PERSISTENCE_OUTPUT']!;
final _phase = Platform.environment['BLACKSMITH_PERSISTENCE_PHASE']!;
final _designClient = _MetadataClient();
final _resourceClient = _MetadataClient();
final _cloudClient = _NoHttp();
late final _NoCloud _cloud;
const _position = GridPos(2, 3);
const _secondPosition = GridPos(4, 1);

class _NoHttp extends http.BaseClient {
  int calls = 0;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    calls++;
    throw StateError('Cloud HTTP is forbidden.');
  }
}

class _NoCloud extends CloudStorageRepository {
  _NoCloud(CloudServicesApi api) : super(api, projectId: 'never-provision');
  int calls = 0;
  @override
  Future<String> createBucket({required int row, required int col}) {
    calls++;
    throw StateError('Provisioning is forbidden.');
  }
}

/// Real metadata HTTP with explicit rejection, delay and response-loss faults.
class _MetadataClient extends http.BaseClient {
  final _real = http.Client();
  final events = <Map<String, Object>>[];
  bool closed = false;
  int posts = 0, puts = 0;
  int losePutNumber = 0;
  bool rejectNextPut = false, held = false;
  async.Completer<void>? holdNextPut;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    _check(
        request.url.origin == _base.origin &&
            RegExp(r'^/(designs|resources|resource-types)($|/)')
                .hasMatch(request.url.path) &&
            (request.method == 'GET' ||
                request.method == 'POST' &&
                    {'/resources', '/designs'}.contains(request.url.path) ||
                request.method == 'PUT' &&
                    RegExp(r'^/designs/[0-9a-f-]+/resources/[0-9a-f-]+$')
                        .hasMatch(request.url.path)),
        'Only metadata API requests are allowed.');
    if (request.method == 'POST') posts++;
    if (request.method == 'PUT') puts++;
    var actual = request;
    if (rejectNextPut && request.method == 'PUT') {
      rejectNextPut = false;
      final payload =
          jsonDecode((request as http.Request).body) as Map<String, dynamic>;
      payload['configuration']['configuration']['location'] =
          'unsupported-region';
      actual = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..body = jsonEncode(payload);
    }
    final response = await _real.send(actual);
    if (request.method == 'PUT' &&
        holdNextPut != null &&
        response.statusCode == 201) {
      held = true;
      await holdNextPut!.future;
      held = false;
      holdNextPut = null;
    }

    events.add({
      'method': actual.method,
      'path': actual.url.path,
      'status': response.statusCode
    });
    if (request.method == 'PUT' && puts == losePutNumber) {
      await response.stream.drain<void>();
      throw http.ClientException(
          'Injected lost response after the real Resource commit.');
    }
    return response;
  }

  @override
  void close() {
    if (closed) return;
    closed = true;
    _real.close();
  }
}

void beforeStartup() {
  if (Engine.singleton.isEditorHint()) return;
  final api = CloudServicesApi(
      baseUrl: 'http://forbidden.invalid', client: _cloudClient);
  _cloud = _NoCloud(api);
  di.sl.registerSingleton<CloudServicesApi>(api, dispose: (api) => api.close());
  di.sl.registerSingleton<CloudStorageRepository>(_cloud);
  di.sl.registerSingleton<DesignRepository>(
      DesignRepository(baseUrl: _base.toString(), client: _designClient),
      dispose: (repository) => repository.close());
  di.sl.registerSingleton<ResourceRepository>(
      ResourceRepository(baseUrl: _base.toString(), client: _resourceClient),
      dispose: (repository) => repository.close());
}

void afterStartup() {
  if (Engine.singleton.isEditorHint()) return;
  async.Timer.run(() async {
    final tree = Engine.singleton.getMainLoop()! as SceneTree;
    try {
      await _until(() => tree.getCurrentScene() != null);
      var scene = tree.getCurrentScene()!;
      final cubit = di.sl<DesignCubit>();
      final grid = di.sl<IsomapGridBloc>();
      _check(cubit.state.active == null && grid.state.tiles.isEmpty,
          'A fresh application must lose all previous in-memory editor state.');
      tree.getRoot()!
        ..setContentScaleMode(WindowContentScaleMode.viewport)
        ..setContentScaleAspect(WindowContentScaleAspect.keep)
        ..setContentScaleSize(Vector2i.fromXY(1280, 800));
      scene.getViewport()!
        ..setDisableInput(false)
        ..call('notify_mouse_entered');
      await _settle(scene);
      checkEditorFraming(scene);
      if (_phase == 'save') {
        await _click(
            scene, _header(scene, 'NewDesign').getGlobalRect().getCenter());
        _enter(scene,
            'Blacksmith Issue55 smoke ${DateTime.now().toUtc().microsecondsSinceEpoch}');
        await _settle(scene);
        await _click(scene, _dialogButton(scene).getGlobalRect().getCenter());
        await _until(() => cubit.state.active != null && !cubit.state.pending);
        await _select(scene);
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        _check(
            cubit.state.configurationDraft != null &&
                grid.state.resources.isEmpty,
            'Cloud Storage opens a draft without a provisional cube.');
        final window = tree.getRoot()!;
        window
          ..setSize(Vector2i.fromXY(960, 640))
          ..setContentScaleSize(Vector2i.fromXY(960, 640));
        await _settle(scene);
        final dialog = scene.getNodeT<Control>(_configurationPath)!;
        final bounds = dialog.getGlobalRect();
        final editor = _json(scene);
        _check(
            bounds.position.x >= 0 &&
                bounds.position.y >= 0 &&
                bounds.end.x <= 960 &&
                bounds.end.y <= 640 &&
                editor.getSize().y >= 180,
            'The modal and usable editor fit the supported native minimum.');
        final template = editor.getText();
        _fillJson(scene, '${'\n' * 70}$template');
        await _settle(scene);
        _check(
            editor.getVScrollBar()!.getMax() >
                editor.getVScrollBar()!.getPage(),
            'Long JSON has native vertical scrolling.');
        editor.setCaretLine(editor.getLineCount() - 1);
        await _capture(scene, 'minimum_json_dialog.png');
        scene.getViewport()!.pushInput(InputEventKey()
          ..setKeycode(Key.escape)
          ..setPressed(true));
        scene.getViewport()!.pushInput(InputEventKey()
          ..setKeycode(Key.escape)
          ..setPressed(false));
        await _settle(scene);
        _check(
            cubit.state.configurationDraft == null &&
                grid.state.resources.isEmpty &&
                _resourceClient.puts == 0,
            'Escape cancels without placement or write.');
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        await _click(scene,
            _configurationButton(scene, 'Close').getGlobalRect().getCenter());
        _check(
            cubit.state.configurationDraft == null &&
                grid.state.resources.isEmpty &&
                _resourceClient.puts == 0,
            'The close button also cancels without placement or write.');
        window
          ..setSize(Vector2i.fromXY(1152, 648))
          ..setContentScaleSize(Vector2i.fromXY(1280, 800));
        await _settle(scene);
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        final firstId = cubit.state.configurationDraft!.resource.localKey;
        _fillJson(scene, '{broken');
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        _check(
            _resourceClient.puts == 0 &&
                grid.state.resources.isEmpty &&
                cubit.state.configurationDraft!.text == '{broken',
            'Syntax errors preserve the form and grid.');
        _fillJson(scene, _document('blacksmith-native-fixture'));
        _resourceClient.rejectNextPut = true;
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(() =>
            !cubit.state.pending &&
            cubit.state.configurationDraft?.error != null);
        _check(
            cubit.state.configurationDraft!.error!.contains('location') &&
                grid.state.resources.isEmpty &&
                cubit.state.configurationDraft!.resource.localKey == firstId,
            'Real backend field rejection preserves text, UUID and empty tile.');
        await _capture(scene, 'configuration_error.png');
        _resourceClient.holdNextPut = async.Completer<void>();
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(() => _resourceClient.held);
        _check(grid.state.resources.isEmpty && cubit.state.pending,
            'Even a committed write cannot show a cube before its response/read-back.');
        await cubit.saveResourceConfiguration();
        _check(_resourceClient.puts == 2,
            'Double submit cannot send a second write.');
        await _capture(scene, 'save_pending.png');
        // A missing/detached view cannot release global pending permissions.
        // Exercise actual native input before restoring composition by reload.
        final selectedBeforeDetach = grid.state.selected;
        final designEditor =
            scene.getNodeT<DesignEditor3D>('DesignLayer/DesignControls')!;
        designEditor.detach();
        designEditor.detach();
        final blockedPoint =
            const GridLayout3D().worldPosition(const GridPos(5, 5));
        final blockedScreenPoint = Workspace3D.project(
            scene,
            (scene as Node3D).toGlobal(
                Vector3(x: blockedPoint.x, y: .12, z: blockedPoint.z)));
        _check(
            selectedBeforeDetach != const GridPos(5, 5) &&
                Workspace3D.canvasRect(scene).hasPoint(blockedScreenPoint),
            'The pending input probe targets a different visible board tile.');
        await _click(scene, blockedScreenPoint);
        await _settle(scene);
        _check(
            cubit.state.pending &&
                _resourceClient.held &&
                grid.state.selected == selectedBeforeDetach &&
                _resourceClient.puts == 2,
            'Detaching the editor cannot unblock native grid picking or duplicate a pending write.');
        GD.print(Variant(
            'BLACKSMITH_ISSUE101_DETACHED_PENDING_INPUT_PASSED native_input=true writes=0'));
        final pendingScene = scene.getInstanceId();
        final pendingComponent = scene
            .getNodeT<ResourceConfigurationEditor3D>(
                'DesignLayer/ConfigurationControls')!
            .getInstanceId();
        _check(tree.reloadCurrentScene() == GDError.ok,
            'Reload during a transmitted configuration write succeeds.');
        await _until(() =>
            tree.getCurrentScene() != null &&
            tree.getCurrentScene()!.getInstanceId() != pendingScene);
        scene = tree.getCurrentScene()!;
        await _settle(scene);
        _check(
            !GD.isInstanceIdValid(pendingComponent) &&
                !cubit.isClosed &&
                cubit.state.pending &&
                _resourceClient.held &&
                grid.state.resources.isEmpty &&
                scene
                    .getNodeT<ResourceConfigurationEditor3D>(
                        'DesignLayer/ConfigurationControls')!
                    .isOpen,
            'The old component is freed; the new view restores the shared pending draft without cancelling its write.');
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        scene.getViewport()!.pushInput(InputEventKey()
          ..setKeycode(Key.escape)
          ..setPressed(true));
        scene.getViewport()!.pushInput(InputEventKey()
          ..setKeycode(Key.escape)
          ..setPressed(false));
        await _settle(scene);
        _check(
            cubit.state.pending &&
                cubit.state.configurationDraft != null &&
                _resourceClient.puts == 2,
            'Reloaded pending dialog blocks native duplicate Save and Escape.');
        GD.print(
            Variant('BLACKSMITH_ISSUE99_PENDING_CONFIGURATION_RELOAD_PASSED'));
        _resourceClient.holdNextPut!.complete();
        await _until(() =>
            cubit.state.configurationDraft == null && !cubit.state.pending);
        _check(grid.state.resources[_position]!.id == firstId,
            'Confirmed create uses the captured UUID.');
        final firstNode = _cube(scene).getInstanceId();
        await _select(scene, _secondPosition);
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        final secondId = cubit.state.configurationDraft!.resource.localKey;
        _fillJson(scene, _document('blacksmith-native-second'));
        _resourceClient.losePutNumber = 3;
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(() =>
            !cubit.state.pending &&
            (cubit.state.configurationDraft?.uncertain ?? false));
        _check(grid.state.resources.length == 1 && secondId != firstId,
            'A lost configured response leaves only the already confirmed cube visible.');
        await _capture(scene, 'save_unknown.png');
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(
            () => cubit.state.configurationDraft == null && cubit.state.saved);
        _check(
            _resourceClient.puts == 3 &&
                grid.state.resources[_secondPosition]!.id == secondId &&
                _cube(scene).getInstanceId() == firstNode,
            'Read-only recovery preserves both original UUIDs and existing nodes.');
        await _select(scene);
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        _check(_json(scene).getText().contains('blacksmith-native-fixture'),
            'Edit opens canonical saved JSON.');
        _fillJson(scene, _document('blacksmith-native-fixture-edited'));
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(() =>
            cubit.state.configurationDraft == null && !cubit.state.pending);
        _check(
            grid.state.resources[_position]!.id == firstId &&
                grid.state.resources[_position]!.revision == 2 &&
                _cube(scene).getInstanceId() == firstNode,
            'Editing retains ID/tile/node and advances revision.');
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        await _click(scene,
            _configurationButton(scene, 'Save').getGlobalRect().getCenter());
        await _until(() =>
            cubit.state.configurationDraft == null && !cubit.state.pending);
        _check(
            grid.state.resources[_position]!.revision == 2 &&
                _resourceClient.puts == 5,
            'Unchanged configuration uses the same row and revision.');
        await cubit.save();
        _check(_resourceClient.posts == 0 && _resourceClient.puts == 5,
            'Header Save does not write configured resources again.');
        final repository = di.sl<ResourceRepository>();
        final records = await repository.listForDesign(cubit.state.active!.id);
        _check(
            records.length == 2 &&
                records.every((r) => r.configuration != null),
            'Both resources have stored v1 configurations.');
        await _capture(scene, 'saved.png');
        window
          ..setSize(Vector2i.fromXY(960, 640))
          ..setContentScaleSize(Vector2i.fromXY(960, 640));
        await _settle(scene);
        checkEditorFraming(scene);
        await _capture(scene, 'minimum_two_resources.png');
        window
          ..setSize(Vector2i.fromXY(1152, 648))
          ..setContentScaleSize(Vector2i.fromXY(1280, 800));
        await _settle(scene);
        final active = cubit.state.active!;
        // A separate explicit legacy fixture verifies the unconfigured path.
        final legacyDesign = await di
            .sl<DesignRepository>()
            .create('Blacksmith Issue55 legacy fixture');
        await repository.createCloudStorage(legacyDesign.id, _position);
        await _open(scene, cubit, legacyDesign.id);
        await _select(scene);
        await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
        _check(
            _json(scene).getText().contains('"projectId": ""') &&
                _json(scene).getText().contains('"bucketName": ""'),
            'Legacy configuration never fabricates identifiers.');
        await _capture(scene, 'legacy_unconfigured.png');
        await _click(scene,
            _configurationButton(scene, 'Cancel').getGlobalRect().getCenter());
        _check(grid.state.resources[_position]!.configuration == null,
            'Cancel preserves the legacy resource.');
        await _open(scene, cubit, active.id);
        await File('$_output/journey.json').writeAsString(jsonEncode({
          'design_id': active.id,
          'design_name': active.name,
          'resources': [
            for (final r in records)
              {
                'id': r.id,
                'x': r.x,
                'y': r.y,
                'revision': r.revision,
                'configured': true,
                'configuration': r.configuration!.values
              }
          ],
          'count': records.length,
          'save_pid': pid,
          'resource_posts': _resourceClient.posts,
          'configuration_puts': _resourceClient.puts,
          'legacy_fixture_posts': 1
        }));
      } else {
        final saved =
            jsonDecode(await File('$_output/journey.json').readAsString())
                as Map<String, dynamic>;
        _check(saved['save_pid'] != pid,
            'Reopen must run in another complete Godot process.');
        await _open(scene, cubit, saved['design_id'] as String);
        _check(
            grid.state.resources.length == 2 &&
                grid.state.tiles[_position] == ResourceKind.cloudStorage &&
                grid.state.tiles[_secondPosition] == ResourceKind.cloudStorage,
            'Both original tiles must restore.');
        for (final entry in saved['resources'] as List<dynamic>) {
          final r = entry as Map<String, dynamic>;
          final restored =
              grid.state.resources[GridPos(r['y'] as int, r['x'] as int)]!;
          _check(
              restored.id == r['id'] &&
                  restored.revision == r['revision'] &&
                  (restored.configuration != null) == r['configured'],
              'Restore exact identities, revisions and optional configurations.');
        }
        _check(
            grid.state.resources[_position]!.configuration!
                    .values['bucketName'] ==
                'blacksmith-native-fixture-edited',
            'Persisted explicit configuration survives full application restart.');
        final nodes = {
          for (final pos in [_position, _secondPosition])
            pos: _cube(scene, pos).getInstanceId()
        };
        await _capture(scene, 'after_relaunch.png');
        for (final position in [_position, _secondPosition]) {
          await _select(scene, position);
          await _choose(scene, Workspace3D.catalog, ResourceKind.cloudStorage);
          final parsed = di
              .sl<ResourceRepository>()
              .parseConfiguration(_json(scene).getText());
          _check(parsed == grid.state.resources[position]!.configuration,
              'The restored JSON editor retains each canonical document.');
          await _capture(
              scene,
              position == _position
                  ? 'restored_configuration.png'
                  : 'restored_second_configuration.png');
          await _click(
              scene,
              _configurationButton(scene, 'Cancel')
                  .getGlobalRect()
                  .getCenter());
        }

        await _open(scene, cubit, saved['design_id'] as String);
        _check(
            nodes.entries
                .every((e) => _cube(scene, e.key).getInstanceId() == e.value),
            'Repeated Open must not duplicate or rebuild unchanged cubes.');
        await _select(scene);
        await _checkPersistedReplacementDenied(scene, cubit, grid);
        _check(
            grid.state.tiles[_position] == ResourceKind.cloudStorage &&
                cubit.state.saved,
            'Persisted kind replacement is blocked instead of silently discarding saved identity/configuration.');
        final previous = scene.getInstanceId();
        _check(tree.reloadCurrentScene() == GDError.ok,
            'Scene reload must succeed.');
        await _until(() =>
            tree.getCurrentScene() != null &&
            tree.getCurrentScene()!.getInstanceId() != previous);
        await _settle(tree.getCurrentScene()!);
        scene = tree.getCurrentScene()!;
        _check(
            nodes.values.every((node) => !GD.isInstanceIdValid(node)) &&
                scene.getNodeT<Node3D>('ResourceRoot')!.getChildCount() == 2,
            'Scene disposal frees old nodes and restores exactly two cubes from shared state.');
        _check(
            _resourceClient.posts == 0 &&
                _resourceClient.puts == 0 &&
                _designClient.posts == 0,
            'Open/repeated Open/reload must issue no write.');
        await File('$_output/reopened.json').writeAsString(jsonEncode({
          ...saved,
          'open_pid': pid,
          'restored': true,
          'count': grid.state.resources.length,
          'resource_posts': _resourceClient.posts,
          'resource_puts': _resourceClient.puts,
          'design_posts': _designClient.posts
        }));
      }
      checkEditorFraming(scene);
      _check(_cloud.calls == 0 && _cloudClient.calls == 0,
          'Zero cloud provisioning and cloud HTTP.');
      await File('$_output/$_phase-http.json').writeAsString(
          jsonEncode([..._designClient.events, ..._resourceClient.events]));
      tree.getRoot()!.emitSignal('tree_exiting');
      await _until(() =>
          cubit.isClosed &&
          grid.isClosed &&
          _resourceClient.closed &&
          _designClient.closed);
      GD.print(Variant('BLACKSMITH_PERSISTENCE_${_phase.toUpperCase()}_PASSED '
          'real_api=true resources=2 cloud_calls=0 cloud_http=0 pid=$pid'));
      tree.quit();
    } catch (error, stack) {
      GD.print(Variant('BLACKSMITH_PERSISTENCE_FAILED: $error\n$stack'));
      tree.quit(exitCode: 1);
    }
  });
}

/// A denied action must stay in the modal, unlike a successful `_choose`.
Future<void> _checkPersistedReplacementDenied(
    Node scene, DesignCubit cubit, IsomapGridBloc grid) async {
  final beforeGrid = grid.state;
  final beforeDesign = cubit.state;
  final beforeResource = beforeGrid.resources[_position]!;
  final nodes = {
    for (final position in beforeGrid.resources.keys)
      position: _cube(scene, position).getInstanceId()
  };
  final writes = (
    _designClient.posts,
    _designClient.puts,
    _resourceClient.posts,
    _resourceClient.puts
  );
  final cloudCalls = (_cloud.calls, _cloudClient.calls);
  _check(
      beforeGrid.selected == _position &&
          beforeResource.id != null &&
          beforeResource.kind == ResourceKind.cloudStorage &&
          beforeResource.configuration != null &&
          beforeDesign.saved,
      'The denied replacement starts on the selected, saved Cloud Storage resource.');

  Button choice(ResourceKind kind) => scene.getNodeT<Button>(
      '${Workspace3D.catalog}/${resourceVisuals3D[kind]!.buttonName}')!;
  final overlay = scene.getNodeT<Control>(Workspace3D.resourceOverlay)!;
  final confirm = scene.getNodeT<Button>(Workspace3D.resourceConfirm)!;
  void checkUnchanged() {
    final resource = grid.state.resources[_position]!;
    _check(
        resource.id == beforeResource.id &&
            resource.kind == beforeResource.kind &&
            resource.configuration == beforeResource.configuration &&
            resource.revision == beforeResource.revision &&
            grid.state == beforeGrid,
        'Denied replacement preserves identity, kind, canonical configuration, revision and the entire grid.');
    _check(
        cubit.state == beforeDesign &&
            cubit.state.saved &&
            cubit.state.configurationDraft == null,
        'Denied replacement does not change Design state or create a configuration draft.');
    _check(
        nodes.entries.every(
            (entry) => _cube(scene, entry.key).getInstanceId() == entry.value),
        'Denied replacement preserves every rendered resource instance.');
    _check(
        writes ==
                (
                  _designClient.posts,
                  _designClient.puts,
                  _resourceClient.posts,
                  _resourceClient.puts
                ) &&
            cloudCalls == (_cloud.calls, _cloudClient.calls),
        'Denied replacement issues no persistence write or cloud operation.');
  }

  await openWorkspaceAction(scene, Workspace3D.libraryToggle);
  await _settle(scene);
  _check(overlay.isVisibleInTree(),
      'Resources opens for the selected persisted resource.');
  _check(!choice(ResourceKind.cloudStorage).isDisabled(),
      'The existing Cloud Storage kind remains available for configuration.');
  for (final kind in resourceVisuals3D.keys
      .where((kind) => kind != ResourceKind.cloudStorage)) {
    _check(choice(kind).isDisabled(),
        'The incompatible ${kind.name} kind must be disabled.');
  }
  _check(confirm.isDisabled(), 'Place Resource starts disabled.');
  checkUnchanged();
  for (final kind in resourceVisuals3D.keys
      .where((kind) => kind != ResourceKind.cloudStorage)) {
    await _click(scene, choice(kind).getGlobalRect().getCenter());
    _check(
        overlay.isVisibleInTree() &&
            confirm.isDisabled() &&
            resourceVisuals3D.keys.every((kind) => !choice(kind).isPressed()),
        'Clicking disabled ${kind.name} neither selects a replacement draft nor enables confirmation or closes Resources.');
    checkUnchanged();
  }
  await _click(scene, confirm.getGlobalRect().getCenter());
  _check(overlay.isVisibleInTree() && confirm.isDisabled(),
      'Clicking disabled Place Resource leaves Resources open.');
  checkUnchanged();
  await _capture(scene, 'persisted_replacement_denied.png');
  await _click(
      scene,
      scene
          .getNodeT<Button>(Workspace3D.resourceCancel)!
          .getGlobalRect()
          .getCenter());
  _check(!overlay.isVisibleInTree(),
      'Explicit Cancel closes Resources after the denied interaction.');
  checkUnchanged();
  GD.print(Variant('BLACKSMITH_PERSISTENCE_REPLACEMENT_DENIED_PASSED '
      'ui=true incompatible_kinds=3 identity=true configuration=true '
      'revision=true nodes=true saved=true writes=0 cloud_calls=0 cancel=true'));
}

Future<void> _open(Node scene, DesignCubit cubit, String id) async {
  await _click(scene, _header(scene, 'OpenDesign').getGlobalRect().getCenter());
  await selectDesignInBrowser(scene, cubit, id);
  await _click(
      scene,
      scene
          .getNodeT<Button>(DesignBrowser3D.confirm)!
          .getGlobalRect()
          .getCenter());
  await _until(() =>
      !cubit.state.dialogOpen &&
      cubit.state.active?.id == id &&
      cubit.state.saved &&
      !cubit.state.pending);
}

void _enter(Node scene, String value) {
  final field = _input(scene);
  field.setText(value);
  // Programmatic set_text does not emit the signal produced by actual typing.
  field.textChanged.emit(value);
}

Button _header(Node scene, String name) =>
    scene.getNodeT<Button>('${Workspace3D.header}/Rows/Actions/$name')!;
LineEdit _input(Node scene) =>
    scene.getNodeT<LineEdit>('DesignLayer/DesignControls/Shade/Dialog/Name')!;
Button _dialogButton(Node scene) =>
    scene.getNodeT<Button>('DesignLayer/DesignControls/Shade/Dialog/Create')!;
Node3D _cube(Node scene, [GridPos position = _position]) {
  final cube = scene.getNodeT<Node3D>(
      'ResourceRoot/Resource_${position.row}_${position.col}')!;
  final p = const GridLayout3D().worldPosition(position);
  _check(
      cube.getSceneFilePath() ==
              resourceVisuals3D[ResourceKind.cloudStorage]!.scenePath &&
          (cube.getPosition() - Vector3(x: p.x, y: .12, z: p.z)).length < 1e-5,
      'Existing Cloud Storage scene must occupy its exact logical tile.');
  return cube;
}

Future<void> _select(Node scene, [GridPos position = _position]) async {
  await dismissWorkspaceMenus(scene);
  final p = const GridLayout3D().worldPosition(position);
  await _click(
      scene,
      Workspace3D.project(
          scene, (scene as Node3D).toGlobal(Vector3(x: p.x, y: .12, z: p.z))));
}

Future<void> _choose(Node scene, String group, ResourceKind kind) async {
  if (group == Workspace3D.catalog &&
      !scene.getNodeT<Control>(Workspace3D.sidebar)!.isVisibleInTree()) {
    await openWorkspaceAction(scene, Workspace3D.libraryToggle);
  }
  await _click(
      scene,
      scene
          .getNodeT<Button>('$group/${resourceVisuals3D[kind]!.buttonName}')!
          .getGlobalRect()
          .getCenter());
  if (group == Workspace3D.catalog) await confirmResourceChoice(scene);
}

void _check(bool value, String message) {
  if (!value) throw StateError(message);
}

Future<void> _until(bool Function() condition) async {
  for (var i = 0; i < 150; i++) {
    if (condition()) return;
    await async.Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('Timed out waiting for the native persistence journey.');
}

Future<void> _settle(Node scene) async {
  await RenderingServer.singleton.framePostDraw.asFuture(scene);
  await async.Future<void>.delayed(const Duration(milliseconds: 150));
  await RenderingServer.singleton.framePostDraw.asFuture(scene);
}

Future<void> _capture(Node scene, String name) async {
  await _settle(scene);
  _check(
      scene
              .getViewport()!
              .getTexture()!
              .getImage()!
              .savePng('$_output/$name') ==
          GDError.ok,
      'Save actual unmodified native Godot rendering.');
}

Future<void> _click(Node scene, Vector2 point) async {
  final viewport = scene.getViewport()!;
  viewport.pushInput(InputEventMouseMotion()..setPosition(point),
      inLocalCoords: true);
  await _settle(scene);
  for (final pressed in [true, false]) {
    viewport.pushInput(
        InputEventMouseButton()
          ..setPosition(point)
          ..setGlobalPosition(point)
          ..setButtonIndex(MouseButton.left)
          ..setPressed(pressed),
        inLocalCoords: true);
    await _settle(scene);
  }
}

const _configurationPath = 'DesignLayer/ConfigurationControls/Shade/Dialog';
TextEdit _json(Node scene) =>
    scene.getNodeT<TextEdit>('$_configurationPath/Json')!;
Button _configurationButton(Node scene, String name) =>
    scene.getNodeT<Button>('$_configurationPath/$name')!;
void _fillJson(Node scene, String text) {
  _json(scene)
    ..setText(text)
    ..textChanged.emit();
}

String _document(String bucket) => di
    .sl<ResourceRepository>()
    .configurationText(ResourceConfiguration(schemaVersion: 1, values: {
      'projectId': 'example-project-123',
      'bucketName': bucket,
      'location': 'europe-west9'
    }));
