import 'dart:async';
import 'package:test/test.dart';
import 'package:blacksmith_front/data/repositories/resource_repository.dart';
import 'package:blacksmith_front/domain/bloc/design/design_cubit.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_event.dart';
import 'package:blacksmith_front/domain/models/design.dart';
import 'package:blacksmith_front/domain/models/grid_position.dart';
import 'package:blacksmith_front/domain/models/persisted_resource.dart';
import 'package:blacksmith_front/domain/models/resource_configuration.dart';
import 'package:blacksmith_front/domain/models/resource_deletion.dart';
import 'package:blacksmith_front/domain/models/resource_kind.dart';
import 'package:blacksmith_front/domain/models/storage_deletion.dart';
import 'package:blacksmith_front/domain/models/storage_deployment.dart';
import 'design_persistence_test.dart' as fixtures;

const position = fixtures.pos;
const neighbor = GridPos(1, 1);
const tag = '"resource-22345678123412341234123456789abc-r1"';
const deployment = StorageDeployment(
    id: fixtures.rid,
    resourceId: fixtures.rid,
    designId: fixtures.id,
    resourceRevision: 1,
    projectId: 'example-project-123',
    bucketName: 'original-bucket',
    location: 'europe-west9',
    status: 'succeeded',
    code: 'verified',
    ownershipVerified: true);

PersistedResource record(
        {StorageDeployment? cloud,
        StorageDeletion? receipt,
        String id = fixtures.rid,
        String designId = fixtures.id,
        GridPos at = position,
        int revision = 1,
        String etag = tag,
        ResourceConfiguration? configuration,
        String configurationState = 'absent'}) =>
    PersistedResource(
        id: id,
        designId: designId,
        position: at,
        revision: revision,
        etag: etag,
        configuration: configuration,
        configurationState: configurationState,
        deployment: cloud,
        deletion: receipt);

StorageDeployment changedDeployment(
        {String? bucketName, bool? ownershipVerified, String? status}) =>
    StorageDeployment(
        id: deployment.id,
        resourceId: deployment.resourceId,
        designId: deployment.designId,
        resourceRevision: deployment.resourceRevision,
        projectId: deployment.projectId,
        bucketName: bucketName ?? deployment.bucketName,
        location: deployment.location,
        status: status ?? deployment.status,
        code: deployment.code,
        ownershipVerified: ownershipVerified ?? deployment.ownershipVerified);

StorageDeletion changedReceipt(StorageDeletion source,
        {String? id,
        String? resourceId,
        String? designId,
        int? resourceRevision,
        String? projectId,
        String? bucketName,
        String? location,
        String? status,
        String? code}) =>
    StorageDeletion(
        id: id ?? source.id,
        resourceId: resourceId ?? source.resourceId,
        designId: designId ?? source.designId,
        resourceRevision: resourceRevision ?? source.resourceRevision,
        projectId: projectId ?? source.projectId,
        bucketName: bucketName ?? source.bucketName,
        location: location ?? source.location,
        status: status ?? source.status,
        code: code ?? source.code);

class Deletions extends fixtures.Resources {
  int deletes = 0, checks = 0;
  final requests = <({
    String operationId,
    ResourceDeletionAction action,
    StorageDeletion? receipt,
    String? requestId
  })>[];
  ResourceDeletionTarget? sent;
  PersistedResource? preflight;
  String? operation;
  String outcome = 'succeeded';
  String code = 'bucket_deleted';
  ResourceFailure? failure;
  Completer<void>? gate;
  StorageDeletion result(ResourceDeletionTarget target, String id) =>
      StorageDeletion(
          id: id,
          resourceId: target.resource.id!,
          designId: target.designId,
          resourceRevision: 1,
          projectId: 'example-project-123',
          bucketName: 'original-bucket',
          location: 'europe-west9',
          status: outcome,
          code: code);
  @override
  Future<PersistedResource> getById(String designId, String id,
          {int rows = 6, int cols = 6}) async =>
      preflight ?? records.singleWhere((r) => r.id == id);
  @override
  Future<void> deleteUnprovisioned(ResourceDeletionTarget target) async {
    deletes++;
    sent = target;
    if (gate != null) await gate!.future;
    if (failure != null) throw failure!;
    records = records.where((r) => r.id != target.resource.id).toList();
  }

  @override
  Future<StorageDeletion> deleteBucket(
      ResourceDeletionTarget target, String operationId,
      {required bool consent,
      ResourceDeletionAction action = ResourceDeletionAction.delete,
      StorageDeletion? receipt,
      String? requestId}) async {
    expect(consent, true);
    deletes++;
    sent = target;
    operation = operationId;
    requests.add((
      operationId: operationId,
      action: action,
      receipt: receipt,
      requestId: requestId
    ));
    if (action == ResourceDeletionAction.retry) expect(requestId, isNotNull);
    if (gate != null) await gate!.future;
    if (failure != null) throw failure!;
    final response = result(target, operationId);
    records = [
      for (final saved in records)
        if (saved.id != target.resource.id)
          saved
        else if (!response.succeeded)
          PersistedResource(
              id: saved.id,
              designId: saved.designId,
              position: saved.position,
              name: saved.name,
              type: saved.type,
              catalogId: saved.catalogId,
              revision: saved.revision,
              etag: saved.etag,
              configuration: saved.configuration,
              configurationState: saved.configurationState,
              deployment: saved.deployment,
              deletion: response)
    ];
    return response;
  }

  @override
  Future<StorageDeletion> checkDeletion(
      ResourceDeletionTarget target, String operationId,
      {bool reconcile = false, StorageDeletion? receipt}) async {
    checks++;
    expect(operationId, operation ?? target.resource.deletion?.id);
    if (outcome == 'succeeded') records = [];
    return result(target, operationId);
  }
}

class Editor extends DesignCubit {
  Editor(super.repository, super.grid, {super.resources});
  void forceContextChange() => emit(state.copyWith(
      active: const Design(
          id: '32345678-1234-1234-1234-123456789abc', name: 'Other')));
}

void main() {
  late IsomapGridBloc grid;
  late Editor cubit;
  late Deletions resources;
  Future<void> tick() => Future<void>.delayed(Duration.zero);
  Future<void> open() async {
    cubit.openExisting();
    cubit.changeOpenId(fixtures.id);
    await cubit.submit();
    grid.add(const TileClicked(position));
    await tick();
  }

  Future<void> request(ResourceDeletionTarget target,
      {ResourceDeletionAction action = ResourceDeletionAction.delete}) async {
    final event = ResourceDeletionRequested(target, action: action);
    grid.add(event);
    await event.completed.future;
  }

  setUp(() {
    grid = IsomapGridBloc();
    resources = Deletions();
    cubit = Editor(fixtures.Designs(), grid, resources: resources);
  });
  tearDown(() async {
    await cubit.close();
    await grid.close();
    resources.close();
  });

  test('no Design or empty tile has no deletion target', () async {
    expect(cubit.deletionTarget(), isNull);
    await open();
    expect(cubit.deletionTarget(), isNull);
  });
  test('unpublished draft removes locally and preserves selection and neighbor',
      () async {
    await open();
    grid.add(PlaceResource(ResourceKind.computeEngine,
        target: grid.state.selected!, context: grid.state.placementContext));
    await tick();
    final target = cubit.deletionTarget()!;
    final selectedNeighbor =
        grid.stream.firstWhere((s) => s.selected == neighbor);
    grid.add(const TileClicked(neighbor));
    await selectedNeighbor;
    grid.add(PlaceResource(ResourceKind.cloudVpn,
        target: grid.state.selected!, context: grid.state.placementContext));
    await tick();
    grid.add(const TileClicked(position));
    await tick();
    await request(target);
    expect(grid.state.resources.containsKey(position), false);
    expect(grid.state.resources[neighbor]!.kind, ResourceKind.cloudVpn);
    expect(grid.state.selected, position);
    expect(resources.deletes, 0);
    expect(resources.gets, 1);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.succeeded);
  });
  test('cancelled confirmation and stale selection never dispatch', () async {
    resources.records = [record()];
    await open();
    final target = cubit.deletionTarget()!;
    final confirmation =
        ResourceDeletionConfirmation(target, cubit.state.deletion);
    expect(resources.deletes, 0);
    grid.add(const TileClicked(neighbor));
    await tick();
    expect(confirmation.matches(cubit.deletionTarget(), cubit.state.deletion),
        false);
    await request(target);
    expect(resources.deletes, 0);
    expect(grid.state.resources.length, 1);
  });
  test(
      'persisted deletion is pending until verified; duplicate and Save cannot race',
      () async {
    resources.records = [record()];
    await open();
    resources.gate = Completer<void>();
    final target = cubit.deletionTarget()!;
    final pending = request(target);
    await tick();
    expect(cubit.state.pending, true);
    expect(grid.state.resources.length, 1);
    await request(target);
    await cubit.save();
    cubit.open();
    grid.add(PlaceResource(ResourceKind.computeEngine,
        target: grid.state.selected!, context: grid.state.placementContext));
    await tick();
    expect(resources.deletes, 1);
    expect(resources.posts, 0);
    expect(grid.state.resources[position]!.id, fixtures.rid);
    resources.gate!.complete();
    await pending;
    expect(grid.state.resources, isEmpty);
    expect(grid.state.selected, position);
    expect(cubit.state.saved, true);
    expect(cubit.state.pending, false);
    await cubit.save();
    expect(resources.posts, 0);
    await open();
    expect(grid.state.resources, isEmpty);
  });
  test('known local failure preserves board and retry succeeds', () async {
    resources.records = [record()];
    await open();
    resources.failure = const ResourceFailure('Rejected.');
    await request(cubit.deletionTarget()!);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
    expect(cubit.state.pending, false);
    expect(grid.state.resources.length, 1);
    resources.failure = null;
    await request(cubit.deletionTarget()!);
    expect(grid.state.resources, isEmpty);
    expect(resources.deletes, 2);
  });
  test(
      'deployed bucket uses frozen identity and retains placement until completion',
      () async {
    resources.records = [record(cloud: deployment)];
    await open();
    final target = cubit.deletionTarget()!;
    expect(
        ResourceDeletionConfirmation(target, cubit.state.deletion).description,
        allOf(contains('original-bucket'), contains('example-project-123'),
            contains('may be irreversible')));
    await request(target);
    expect(resources.deletes, 1);
    expect(resources.sent, target);
    expect(grid.state.resources, isEmpty);
  });
  test('same-session retry accepts the expected newly persisted failed receipt',
      () async {
    resources.records = [record(cloud: deployment)];
    await open();
    final target = cubit.deletionTarget()!;
    resources.outcome = 'failed';
    resources.code = 'bucket_not_empty';
    await request(target);
    final failed = cubit.state.deletion.receipt!;
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
    expect(grid.state.resources[position], target.resource);
    expect(target.resource.deletion, isNull);
    expect(resources.requests.single.action, ResourceDeletionAction.delete);
    expect(resources.requests.single.requestId, isNull);
    expect(failed.id, resources.requests.single.operationId);

    // The backend persists the receipt even though the retained grid snapshot
    // predates the deletion. Retry without reopening or changing the resource.
    resources.records = [record(cloud: deployment, receipt: failed)];
    resources.outcome = 'succeeded';
    resources.code = 'bucket_deleted';
    resources.gate = Completer<void>();
    final confirmation = ResourceDeletionConfirmation(
        cubit.deletionTarget()!, cubit.state.deletion);
    expect(confirmation.action, ResourceDeletionAction.retry);
    final retry = request(confirmation.target, action: confirmation.action);
    await tick();
    expect(resources.deletes, 2);
    expect(grid.state.resources[position], target.resource);
    expect(cubit.state.deletion.pending, true);
    final sent = resources.requests.last;
    expect(sent.action, ResourceDeletionAction.retry);
    expect(sent.operationId, failed.id);
    expect(sent.receipt, failed);
    expect(PersistedResource.validId(sent.requestId!), true);
    resources.gate!.complete();
    await retry;
    expect(cubit.state.deletion.status, ResourceDeletionStatus.succeeded);
    expect(cubit.state.deletion.operationId, failed.id);
    expect(grid.state.resources, isEmpty);
    expect(
        resources.gets, 2); // Initial load and authoritative success read-back.
  });
  test(
      'retry accepts an updated receipt while the grid retains an older receipt',
      () async {
    const failed = StorageDeletion(
        id: fixtures.id,
        resourceId: fixtures.rid,
        designId: fixtures.id,
        resourceRevision: 1,
        projectId: 'example-project-123',
        bucketName: 'original-bucket',
        location: 'europe-west9',
        status: 'failed',
        code: 'bucket_not_empty');
    resources.records = [record(cloud: deployment, receipt: failed)];
    await open();
    resources.outcome = 'failed';
    resources.code = 'provider_rejected';
    await request(cubit.deletionTarget()!,
        action: ResourceDeletionAction.retry);
    final updated = cubit.state.deletion.receipt!;
    expect(updated.id, failed.id);
    expect(updated.code, 'provider_rejected');
    expect(grid.state.resources[position]!.deletion, failed);
    expect(resources.records.single.deletion, updated);
    expect(resources.deletes, 1);

    resources.outcome = 'succeeded';
    resources.code = 'bucket_deleted';
    await request(cubit.deletionTarget()!,
        action: ResourceDeletionAction.retry);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.succeeded);
    expect(grid.state.resources, isEmpty);
    expect(resources.requests, hasLength(2));
    expect(
        resources.requests.every((r) =>
            r.operationId == failed.id &&
            r.action == ResourceDeletionAction.retry),
        true);
    final requestIds = resources.requests.map((r) => r.requestId).toSet();
    expect(requestIds, hasLength(2));
    expect(requestIds.every((id) => PersistedResource.validId(id!)), true);
    expect(resources.requests.last.receipt, updated);
  });
  for (final change in <String, PersistedResource Function(StorageDeletion)>{
    'resource identity': (receipt) =>
        record(cloud: deployment, receipt: receipt, id: fixtures.id),
    'Design identity': (receipt) =>
        record(cloud: deployment, receipt: receipt, designId: fixtures.rid),
    'position': (receipt) =>
        record(cloud: deployment, receipt: receipt, at: neighbor),
    'revision': (receipt) =>
        record(cloud: deployment, receipt: receipt, revision: 2),
    'ETag': (receipt) =>
        record(cloud: deployment, receipt: receipt, etag: 'changed-revision'),
    'configuration': (receipt) => record(
        cloud: deployment,
        receipt: receipt,
        configuration: ResourceConfiguration(schemaVersion: 1, values: {
          'projectId': 'example-project-123',
          'bucketName': 'changed-bucket',
          'location': 'europe-west9'
        })),
    'configuration state': (receipt) => record(
        cloud: deployment, receipt: receipt, configurationState: 'validated'),
    'deployment target': (receipt) => record(
        cloud: changedDeployment(bucketName: 'changed-bucket'),
        receipt: receipt),
    'deployment ownership': (receipt) => record(
        cloud: changedDeployment(ownershipVerified: false), receipt: receipt),
    'deployment lifecycle': (receipt) =>
        record(cloud: changedDeployment(status: 'unknown'), receipt: receipt),
    'missing deployment': (receipt) => record(receipt: receipt),
    'missing receipt': (receipt) => record(cloud: deployment),
    for (final field in <String, StorageDeletion Function(StorageDeletion)>{
      'operation identity': (receipt) =>
          changedReceipt(receipt, id: fixtures.id),
      'resource identity': (receipt) =>
          changedReceipt(receipt, resourceId: fixtures.id),
      'Design identity': (receipt) =>
          changedReceipt(receipt, designId: fixtures.rid),
      'revision': (receipt) => changedReceipt(receipt, resourceRevision: 2),
      'project': (receipt) =>
          changedReceipt(receipt, projectId: 'other-project'),
      'bucket': (receipt) =>
          changedReceipt(receipt, bucketName: 'other-bucket'),
      'location': (receipt) => changedReceipt(receipt, location: 'us-central1'),
      'lifecycle': (receipt) => changedReceipt(receipt, status: 'unknown'),
      'result code': (receipt) =>
          changedReceipt(receipt, code: 'provider_rejected'),
    }.entries)
      'receipt ${field.key}': (receipt) =>
          record(cloud: deployment, receipt: field.value(receipt)),
  }.entries) {
    test('retry still rejects a changed ${change.key}', () async {
      resources.records = [record(cloud: deployment)];
      await open();
      final target = cubit.deletionTarget()!;
      resources.outcome = 'failed';
      resources.code = 'bucket_not_empty';
      await request(target);
      final receipt = cubit.state.deletion.receipt!;
      resources.preflight = change.value(receipt);
      resources.outcome = 'succeeded';
      resources.code = 'bucket_deleted';
      await request(cubit.deletionTarget()!,
          action: ResourceDeletionAction.retry);
      expect(resources.deletes, 1); // No second command reached the repository.
      expect(grid.state.resources[position], target.resource);
      expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
      expect(cubit.state.deletion.receipt, receipt);
      expect(cubit.state.deletion.message, contains('The resource changed.'));
    });
  }
  test('initial deletion cannot adopt an unexpected server receipt', () async {
    resources.records = [record(cloud: deployment)];
    await open();
    final target = cubit.deletionTarget()!;
    resources.preflight = record(
        cloud: deployment, receipt: resources.result(target, fixtures.id));
    await request(target);
    expect(resources.deletes, 0);
    expect(grid.state.resources[position], target.resource);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
    expect(cubit.state.deletion.message, contains('The resource changed.'));
  });
  for (final status in ['pending', 'unknown', 'failed']) {
    test('$status outcome retains placement and safe recovery', () async {
      resources.records = [record(cloud: deployment)];
      await open();
      resources.outcome = status;
      resources.code =
          status == 'failed' ? 'bucket_not_empty' : 'provider_timeout';
      await request(cubit.deletionTarget()!);
      expect(grid.state.resources.length, 1);
      expect(cubit.state.pending, false);
      expect(
          cubit.state.deletion.status,
          status == 'failed'
              ? ResourceDeletionStatus.failed
              : ResourceDeletionStatus.reconciliationRequired);
      final operation = resources.operation;
      resources.outcome = 'succeeded';
      resources.code = 'bucket_deleted';
      await request(cubit.deletionTarget()!,
          action: status == 'failed'
              ? ResourceDeletionAction.retry
              : ResourceDeletionAction.reconcile);
      expect(grid.state.resources, isEmpty);
      expect(resources.operation, operation);
      expect(resources.deletes, status == 'failed' ? 2 : 1);
    });
  }
  test(
      'lost cloud response retains original operation and only checks on recovery',
      () async {
    resources.records = [record(cloud: deployment)];
    await open();
    resources.failure =
        const ResourceFailure('Lost response.', ambiguous: true);
    await request(cubit.deletionTarget()!);
    expect(cubit.state.deletion.unresolved, true);
    await request(cubit.deletionTarget()!);
    expect(resources.deletes, 1);
    resources.failure = null;
    await request(cubit.deletionTarget()!,
        action: ResourceDeletionAction.reconcile);
    expect(resources.deletes, 1);
    expect(resources.checks, 1);
    expect(grid.state.resources, isEmpty);
  });
  test(
      'restart hydrates receipt and checks its original UUID without a new delete',
      () async {
    final receipt = StorageDeletion(
        id: fixtures.id,
        resourceId: fixtures.rid,
        designId: fixtures.id,
        resourceRevision: 1,
        projectId: 'example-project-123',
        bucketName: 'original-bucket',
        location: 'europe-west9',
        status: 'unknown',
        code: 'execution_interrupted');
    resources.records = [record(cloud: deployment, receipt: receipt)];
    await open();
    final target = cubit.deletionTarget()!;
    expect(ResourceDeletionConfirmation(target, cubit.state.deletion).checks,
        true);
    await request(target, action: ResourceDeletionAction.reconcile);
    expect(resources.deletes, 0);
    expect(resources.checks, 1);
    expect(grid.state.resources, isEmpty);
  });
  test('unknown deployment or ownership cannot initiate deletion', () async {
    resources.records = [
      record(
          cloud: const StorageDeployment(
              id: fixtures.id,
              resourceId: fixtures.rid,
              designId: fixtures.id,
              resourceRevision: 1,
              projectId: 'example-project-123',
              bucketName: 'original-bucket',
              location: 'europe-west9',
              status: 'unknown',
              code: 'provider_timeout',
              ownershipVerified: false))
    ];
    await open();
    final target = cubit.deletionTarget()!;
    expect(target.blockedReason, isNotNull);
    await request(target);
    expect(resources.deletes, 0);
    expect(grid.state.resources.length, 1);
  });
  test('completion cannot mutate another active Design', () async {
    resources.records = [record(cloud: deployment)];
    await open();
    resources.gate = Completer<void>();
    final target = cubit.deletionTarget()!;
    final pending = request(target);
    await tick();
    cubit.forceContextChange();
    resources.gate!.complete();
    await pending;
    expect(cubit.state.active!.name, 'Other');
    expect(grid.state.resources[position]!.id, fixtures.rid);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.idle);
  });

  test(
      'a changed backend revision rejects the captured confirmation without deletion',
      () async {
    resources.records = [record()];
    await open();
    final target = cubit.deletionTarget()!;
    resources.records = [
      const PersistedResource(
          id: fixtures.rid,
          designId: fixtures.id,
          position: position,
          revision: 2,
          etag: 'new-revision')
    ];
    await request(target);
    expect(resources.deletes, 0);
    expect(grid.state.resources[position]!.revision, 1);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
  });
  test(
      'unconfirmed local delete can be checked, then deliberately retried if still present',
      () async {
    resources.records = [record()];
    await open();
    resources.failure =
        const ResourceFailure('Lost response.', ambiguous: true);
    await request(cubit.deletionTarget()!);
    expect(cubit.state.deletion.unresolved, true);
    resources.failure = null;
    await request(cubit.deletionTarget()!,
        action: ResourceDeletionAction.reconcile);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
    expect(resources.deletes, 1);
    await request(cubit.deletionTarget()!);
    expect(resources.deletes, 2);
    expect(grid.state.resources, isEmpty);
  });
  test(
      'cloud success followed by read-back failure remains recoverable and is not resubmitted',
      () async {
    resources.records = [record(cloud: deployment)];
    await open();
    resources.failRead = true;
    await request(cubit.deletionTarget()!);
    expect(cubit.state.deletion.unresolved, true);
    expect(grid.state.resources.length, 1);
    expect(resources.deletes, 1);
    resources.failRead = false;
    await request(cubit.deletionTarget()!,
        action: ResourceDeletionAction.reconcile);
    expect(grid.state.resources, isEmpty);
    expect(resources.deletes, 1);
  });
  test(
      'reopening metadata saved from a local UUID recovers by persisted identity',
      () async {
    await open();
    grid.add(PlaceResource(ResourceKind.cloudStorage,
        target: grid.state.selected!, context: grid.state.placementContext));
    await tick();
    await cubit.save();
    final original = cubit.deletionTarget()!;
    expect(original.resource.localKey, isNot(original.resource.id));
    resources.failure =
        const ResourceFailure('Lost response.', ambiguous: true);
    await request(original);
    resources.failure = null;
    await open();
    final restored = cubit.deletionTarget()!;
    expect(restored.resource.localKey, restored.resource.id);
    expect(ResourceDeletionConfirmation(restored, cubit.state.deletion).checks,
        true);
    await request(restored, action: ResourceDeletionAction.reconcile);
    expect(cubit.state.deletion.status, ResourceDeletionStatus.failed);
    await request(cubit.deletionTarget()!);
    expect(grid.state.resources, isEmpty);
    expect(resources.deletes, 2);
  });
  test('queued removal rechecks the active Design in the grid owner', () async {
    resources.records = [record()];
    await open();
    final target = cubit.deletionTarget()!;
    cubit.forceContextChange();
    final acknowledgment = ApplyResourceDeletion(target);
    grid.add(acknowledgment);
    expect(await acknowledgment.applied.future, false);
    expect(grid.state.resources[position]!.id, fixtures.rid);
    expect(resources.deletes, 0);
  });
}
