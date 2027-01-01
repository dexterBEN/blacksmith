import 'package:bloc/bloc.dart';
import '../../models/resource_kind.dart';
import '../../models/resource_deletion.dart';
import 'isomap_grid_event.dart';
import 'isomap_grid_state.dart';

class IsomapGridBloc extends Bloc<IsomapGridEvent, IsomapGridState> {
  Future<void> Function(ResourceDeletionTarget, ResourceDeletionAction)?
      _delete;
  bool Function()? _deletionPending;
  bool Function(ResourceDeletionTarget)? _deletionCurrent;

  /// DesignCubit remains the persistence owner; this BLoC receives user intents.
  void Function() bindDeletion(
      {required Future<void> Function(
              ResourceDeletionTarget, ResourceDeletionAction)
          request,
      required bool Function() pending,
      required bool Function(ResourceDeletionTarget) current}) {
    _delete = request;
    _deletionPending = pending;
    _deletionCurrent = current;
    return () {
      if (identical(_delete, request)) {
        _delete = null;
        _deletionPending = null;
        _deletionCurrent = null;
      }
    };
  }

  IsomapGridBloc({
    int rows = IsomapGridState.defaultRows,
    int cols = IsomapGridState.defaultCols,
  }) : super(IsomapGridState.initial(rows: rows, cols: cols)) {
    on<RestoreDesignResources>((event, emit) {
      var accepted = false;
      try {
        if (!(_deletionPending?.call() ?? false) &&
            event.resources.keys.every(state.contains)) {
          emit(state.copyWith(
              resources: event.resources,
              clearSelection: true,
              invalidatePlacement: true));
          accepted = true;
        }
      } on ArgumentError {
        // Reject the entire invalid snapshot; never partially hydrate.
      }
      event.applied.complete(accepted);
    });
    on<ConfirmResourceSaved>((event, emit) {
      final current = state.resources[event.position];
      final accepted = !(_deletionPending?.call() ?? false) &&
          current != null &&
          current.localKey == event.sent.localKey &&
          current.kind == event.sent.kind;
      if (accepted) {
        emit(state.copyWith(resources: {
          ...state.resources,
          event.position: current.confirm(event.record, event.sent)
        }));
      }
      event.applied.complete(accepted);
    });
    on<ChangeResourceConfiguration>((event, emit) {
      if (_deletionPending?.call() ?? false) return;
      final current = state.resources[event.position];
      if (current == null || current.kind != ResourceKind.cloudStorage) return;
      emit(state.copyWith(resources: {
        ...state.resources,
        event.position: current.withConfiguration(event.configuration)
      }));
    });
    on<ApplyConfiguredResource>((event, emit) {
      var accepted = false;
      try {
        if (!(_deletionPending?.call() ?? false) &&
            state.contains(event.position) &&
            state.resources[event.position] == event.original) {
          emit(state.copyWith(resources: {
            ...state.resources,
            event.position: event.intent.confirm(event.record, event.intent)
          }));
          accepted = true;
        }
      } on ArgumentError {/* Do not overwrite an incompatible snapshot. */}
      event.applied.complete(accepted);
    });
    on<ClearTileSelection>(
        (event, emit) => emit(state.copyWith(clearSelection: true)));
    on<TileClicked>(_onTileClicked);
    on<PlaceResource>(_onPlaceResource);
    on<ResetGridForNewDesign>((event, emit) {
      if (!(_deletionPending?.call() ?? false)) {
        emit(IsomapGridState.initial(rows: state.rows, cols: state.cols));
      }
    });
    on<ResourceDeletionRequested>((event, emit) async {
      try {
        await _delete?.call(event.target, event.action);
      } finally {
        event.completed.complete();
      }
    });
    on<ApplyResourceDeletion>((event, emit) {
      final target = event.target;
      final accepted = (_deletionCurrent?.call(target) ?? false) &&
          state.resources[target.position] == target.resource;
      if (accepted) {
        final resources = {...state.resources}..remove(target.position);
        emit(state.copyWith(resources: resources));
      }
      event.applied.complete(accepted);
    });
  }

  /// Preserves the existing visual-only diagnostic fallback without giving
  /// Godot nodes a second logical grid state or constructing an HTTP client.
  IsomapGridBloc.local({
    int rows = IsomapGridState.defaultRows,
    int cols = IsomapGridState.defaultCols,
  }) : this(rows: rows, cols: cols);

  void _onTileClicked(
    TileClicked event,
    Emitter<IsomapGridState> emit,
  ) {
    if (state.contains(event.pos)) {
      emit(state.copyWith(selected: event.pos));
    }
  }

  void _onPlaceResource(
    PlaceResource event,
    Emitter<IsomapGridState> emit,
  ) {
    // Re-delivery of the same command must not reinterpret a completed result.
    if (event.completed.isCompleted) return;
    var result = ResourcePlacementResult.rejected;
    try {
      if ((_deletionPending?.call() ?? false) ||
          !state.contains(event.target) ||
          state.selected != event.target ||
          !identical(state.placementContext, event.context)) {
        return;
      }
      final previous = state.resources[event.target];
      if (previous?.kind == event.kind) {
        result = ResourcePlacementResult.noOp;
        return;
      }
      if (previous?.id != null) return;
      emit(state.copyWith(tiles: {...state.tiles, event.target: event.kind}));
      result = ResourcePlacementResult.applied;
    } finally {
      // Rejection/no-op need no state emission; this belongs to this command.
      event.completed.complete(result);
    }
  }
}
