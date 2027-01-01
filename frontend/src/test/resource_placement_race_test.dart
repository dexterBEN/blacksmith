import 'package:test/test.dart';
import 'package:blacksmith_front/core/di/service_locator.dart' as di;
import 'package:blacksmith_front/data/repositories/cloud_storage_repository.dart';
import 'package:blacksmith_front/data/services/cloud_services_api.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_bloc.dart';
import 'package:blacksmith_front/domain/bloc/isomap_grid/isomap_grid_event.dart';
import 'package:blacksmith_front/domain/models/grid_position.dart';
import 'package:blacksmith_front/domain/models/placed_resource.dart';
import 'package:blacksmith_front/domain/models/resource_kind.dart';
import 'package:blacksmith_front/presentation/editor_3d/resource_picker_draft.dart';
import 'support/fakes.dart';

const a = GridPos(1, 1), b = GridPos(2, 2), unrelated = GridPos(5, 5);
const kind = ResourceKind.computeEngine;
const sentinel = PlacedResource(
    localKey: 'unrelated',
    kind: ResourceKind.cloudStorage,
    id: 'persisted-unrelated',
    designId: 'original-design',
    revision: 7,
    etag: 'etag-unrelated');

// Drain already queued stream notifications with an event-loop sentinel, rather
// than adding delays to a reducer or replacing BLoC's scheduler.
Future<void> drainQueuedNotifications() => Future<void>(() {});

void main() {
  late IsomapGridBloc grid;
  late FakeRepository repository;

  PlaceResource intent({ResourceKind choice = kind, GridPos target = a}) =>
      PlaceResource(choice,
          target: target, context: grid.state.placementContext);

  Future<ResourcePlacementResult> dispatch(PlaceResource command) {
    grid.add(command);
    return command.completed.future;
  }

  Future<void> restore(Map<GridPos, PlacedResource> resources) async {
    final event = RestoreDesignResources.resources(resources);
    grid.add(event);
    expect(await event.applied.future, isTrue);
  }

  Future<void> select(GridPos position) async {
    final selected = grid.stream.firstWhere((s) => s.selected == position);
    grid.add(TileClicked(position));
    await selected;
  }

  setUp(() async {
    await di.disposeServiceLocator();
    repository = FakeRepository();
    di.sl.registerSingleton<CloudServicesApi>(repository.api,
        dispose: (api) => api.close());
    di.sl.registerSingleton<CloudStorageRepository>(repository);
    di.setupServiceLocator();
    grid = di.sl<IsomapGridBloc>();
    await restore({unrelated: sentinel});
    await select(a);
  });
  tearDown(() async {
    await di.disposeServiceLocator();
    expect(repository.calls, isEmpty);
    expect(repository.client.requests, 0);
  });

  test('queued B cannot redirect an intent captured on A', () async {
    final before = grid.state.resources;
    final command = intent();
    grid.add(const TileClicked(b));
    expect(grid.state.selected, a);
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    await drainQueuedNotifications();
    expect(grid.state.selected, b);
    expect(grid.state.resources, before);
    expect(identical(grid.state.resources[unrelated], sentinel), isTrue);
  });

  test('selection away and back to A invalidates the old intent', () async {
    final before = grid.state.resources;
    final command = intent();
    grid.add(const TileClicked(b));
    grid.add(const TileClicked(a));
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    await drainQueuedNotifications();
    expect(grid.state.selected, a);
    expect(grid.state.resources, before);
  });

  test('same-kind A cannot produce an extra placement at B', () async {
    const same = PlacedResource(localKey: 'same-A', kind: kind);
    await restore({unrelated: sentinel, a: same});
    await select(a);
    final before = grid.state.resources;
    final command = intent();
    grid.add(const TileClicked(b));
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    await drainQueuedNotifications();
    expect(grid.state.selected, b);
    expect(grid.state.resources, before);
    expect(identical(grid.state.resources[a], same), isTrue);
  });

  test('restore plus same-coordinate reselect cannot accept an old intent',
      () async {
    const next = PlacedResource(localKey: 'next', kind: ResourceKind.cloudVpn);
    final command = intent();
    final restore = RestoreDesignResources.resources({unrelated: next});
    grid.add(restore);
    grid.add(const TileClicked(a));
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    expect(await restore.applied.future, isTrue);
    await drainQueuedNotifications();
    expect(grid.state.selected, a);
    expect(grid.state.resources, {unrelated: next});
  });

  test('valid placement acknowledges applied and changes only A', () async {
    final before = grid.state.resources;
    expect(await dispatch(intent()), ResourcePlacementResult.applied);
    final placed = grid.state.resources[a]!;
    expect(placed.kind, kind);
    expect(placed.id, isNull);
    expect(before, {unrelated: sentinel});
    expect(grid.state.resources, {unrelated: sentinel, a: placed});
    expect(identical(grid.state.resources[unrelated], sentinel), isTrue);
    expect(grid.state.selected, a);
  });

  test('placement handled before later B retains its successful result',
      () async {
    final command = intent();
    grid.add(command);
    grid.add(const TileClicked(b));
    expect(await command.completed.future, ResourcePlacementResult.applied);
    await drainQueuedNotifications();
    expect(grid.state.selected, b);
    expect(grid.state.resources,
        {unrelated: sentinel, a: grid.state.resources[a]!});
    expect(grid.state.tiles[a], kind);
    expect(await command.completed.future, ResourcePlacementResult.applied);
  });

  for (final clear in [true, false]) {
    test('${clear ? 'clear' : 'reset'} followed by A rejects old intent',
        () async {
      final command = intent();
      grid.add(
          clear ? const ClearTileSelection() : const ResetGridForNewDesign());
      grid.add(const TileClicked(a));
      expect(await dispatch(command), ResourcePlacementResult.rejected);
      await drainQueuedNotifications();
      expect(grid.state.selected, a);
      expect(grid.state.resources, clear ? {unrelated: sentinel} : {});
    });
  }

  test('already-observed away/back selection still rejects old intent',
      () async {
    final command = intent();
    final before = grid.state.resources;
    await select(b);
    await select(a);
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    expect(grid.state.resources, before);
  });

  test('identical empty restore also replaces placement context', () async {
    await restore({});
    final context = grid.state.placementContext;
    final command = intent();
    await restore({});
    expect(identical(grid.state.placementContext, context), isFalse);
    await select(a);
    expect(await dispatch(command), ResourcePlacementResult.rejected);
    expect(grid.state.resources, isEmpty);
  });

  test('valid same-kind command acknowledges no-op without another emission',
      () async {
    expect(await dispatch(intent()), ResourcePlacementResult.applied);
    final before = grid.state;
    var emissions = 0;
    final subscription = grid.stream.listen((_) => emissions++);
    expect(await dispatch(intent()), ResourcePlacementResult.noOp);
    await drainQueuedNotifications();
    expect(identical(grid.state, before), isTrue);
    expect(emissions, 0);
    await subscription.cancel();
  });

  test('persisted replacement rejects while persisted same-kind is a no-op',
      () async {
    const saved = PlacedResource(
        localKey: 'saved-A',
        kind: ResourceKind.cloudStorage,
        id: 'saved-id',
        designId: 'original-design',
        revision: 9,
        etag: 'saved-etag');
    await restore({unrelated: sentinel, a: saved});
    await select(a);
    final before = grid.state;
    expect(await dispatch(intent()), ResourcePlacementResult.rejected);
    expect(await dispatch(intent(choice: ResourceKind.cloudStorage)),
        ResourcePlacementResult.noOp);
    expect(identical(grid.state, before), isTrue);
    expect(identical(grid.state.resources[a], saved), isTrue);
  });

  test('valid local replacement creates new identity and preserves neighbor',
      () async {
    const local =
        PlacedResource(localKey: 'previous-A', kind: ResourceKind.cloudVpn);
    await restore({unrelated: sentinel, a: local});
    await select(a);
    expect(await dispatch(intent()), ResourcePlacementResult.applied);
    final placed = grid.state.resources[a]!;
    expect(placed.kind, kind);
    expect(placed.localKey, isNot(local.localKey));
    expect(grid.state.resources, {unrelated: sentinel, a: placed});
    expect(identical(grid.state.resources[unrelated], sentinel), isTrue);
  });

  test('out-of-bounds target rejects without mutation', () async {
    final before = grid.state;
    expect(await dispatch(intent(target: const GridPos(99, 99))),
        ResourcePlacementResult.rejected);
    expect(identical(grid.state, before), isTrue);
  });

  test('pending deletion rejects even a same-kind command', () async {
    expect(await dispatch(intent()), ResourcePlacementResult.applied);
    final before = grid.state;
    grid.bindDeletion(
        request: (_, __) async {}, pending: () => true, current: (_) => false);
    expect(await dispatch(intent()), ResourcePlacementResult.rejected);
    expect(identical(grid.state, before), isTrue);
  });

  test('separate commands have independent applied and no-op acknowledgements',
      () async {
    final first = intent(), second = intent();
    grid.add(first);
    grid.add(second);
    expect(await first.completed.future, ResourcePlacementResult.applied);
    expect(await second.completed.future, ResourcePlacementResult.noOp);
    expect(grid.state.resources.keys.toSet(), {a, unrelated});
  });

  test('same command re-delivery cannot complete or apply twice', () async {
    final command = intent();
    grid.add(command);
    grid.add(command);
    expect(await command.completed.future, ResourcePlacementResult.applied);
    final before = grid.state;
    await drainQueuedNotifications();
    expect(identical(grid.state, before), isTrue);
    expect(grid.state.resources.keys.toSet(), {a, unrelated});
  });

  test('failed restore preserves context and a still-valid command', () async {
    final command = intent();
    final context = grid.state.placementContext;
    final invalid = RestoreDesignResources.resources({
      const GridPos(99, 99): PlacedResource.local(ResourceKind.cloudStorage)
    });
    grid.add(invalid);
    expect(await invalid.applied.future, isFalse);
    expect(identical(grid.state.placementContext, context), isTrue);
    expect(await dispatch(command), ResourcePlacementResult.applied);
  });

  test('context token from another BLoC cannot authorize placement', () async {
    final other = IsomapGridBloc.local();
    addTearDown(other.close);
    final selected = other.stream.firstWhere((s) => s.selected == a);
    other.add(const TileClicked(a));
    await selected;
    final command = intent();
    other.add(command);
    expect(await command.completed.future, ResourcePlacementResult.rejected);
    expect(other.state.resources, isEmpty);
    expect(grid.state.resources, {unrelated: sentinel});
  });

  test('close drains an accepted command and resolves its exact result',
      () async {
    final command = intent();
    grid.add(command);
    await grid.close();
    expect(await command.completed.future, ResourcePlacementResult.applied);
    expect(grid.state.resources.keys.toSet(), {a, unrelated});
  });

  for (final reject in [false, true]) {
    test('late ${reject ? 'rejection' : 'success'} cannot alter a new draft',
        () async {
      final context = grid.state.placementContext;
      final draft = ResourcePickerDraft()
        ..open(a)
        ..choose(kind);
      PlaceResource? command;
      var calls = 0;
      Future<void> place(ResourceKind choice, GridPos target) async {
        calls++;
        command = PlaceResource(choice, target: target, context: context);
        if (reject) grid.add(const TileClicked(b));
        grid.add(command!);
        final result = await command!.completed.future;
        if (result == ResourcePlacementResult.rejected) {
          throw const ResourcePickerFailure('Stale intent');
        }
      }

      final old = draft.confirm(eligible: true, place: place);
      expect(await draft.confirm(eligible: true, place: place), isFalse);
      draft.close();
      draft.open(b);
      draft.choose(ResourceKind.cloudVpn);
      expect(await old, isFalse);
      await drainQueuedNotifications();
      expect(calls, 1);
      expect(
          await command!.completed.future,
          reject
              ? ResourcePlacementResult.rejected
              : ResourcePlacementResult.applied);
      expect(draft.target, b);
      expect(draft.chosen, ResourceKind.cloudVpn);
      expect(draft.active, isTrue);
      expect(draft.pending, isFalse);
      expect(draft.error, isNull);
      expect(
          grid.state.resources,
          reject
              ? {unrelated: sentinel}
              : {unrelated: sentinel, a: grid.state.resources[a]!});
    });
  }
}
