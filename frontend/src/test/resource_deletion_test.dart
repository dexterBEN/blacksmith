import 'dart:async';
import 'package:test/test.dart';
import 'package:blacksmith_front/data/repositories/resource_repository.dart';
import 'package:blacksmith_front/domain/bloc/design/design_cubit.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_event.dart';
import 'package:blacksmith_front/domain/models/design.dart';
import 'package:blacksmith_front/domain/models/grid_position.dart';
import 'package:blacksmith_front/domain/models/persisted_resource.dart';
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
        {StorageDeployment? cloud, StorageDeletion? receipt}) =>
    PersistedResource(
        id: fixtures.rid,
        designId: fixtures.id,
        position: position,
        etag: tag,
        deployment: cloud,
        deletion: receipt);

class Deletions extends fixtures.Resources {
  int deletes = 0, checks = 0;
  ResourceDeletionTarget? sent;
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
      records.singleWhere((r) => r.id == id);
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
    if (action == ResourceDeletionAction.retry) expect(requestId, isNotNull);
    if (gate != null) await gate!.future;
    if (failure != null) throw failure!;
    if (outcome == 'succeeded') records = [];
    return result(target, operationId);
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
    grid.add(const PlaceResource(ResourceKind.computeEngine));
    await tick();
    final target = cubit.deletionTarget()!;
    grid.add(const TileClicked(neighbor));
    grid.add(const PlaceResource(ResourceKind.cloudVpn));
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
    grid.add(const PlaceResource(ResourceKind.computeEngine));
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
    grid.add(const PlaceResource(ResourceKind.cloudStorage));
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
