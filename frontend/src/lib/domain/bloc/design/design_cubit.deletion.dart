part of 'design_cubit.dart';

extension ResourceDeletionCoordination on DesignCubit {
  bool get _deletionBlocksEdits =>
      state.deletion.pending ||
      state.deletion.unresolved ||
      state.deletion.receipt != null ||
      _grid.state.resources.values.any((resource) => resource.deletion != null);

  ResourceDeletionTarget? deletionTarget() {
    final design = state.active, position = _grid.state.selected;
    final resource = _grid.state.resources[position];
    if (isClosed ||
        design == null ||
        position == null ||
        resource == null ||
        state.pending ||
        state.modalOpen ||
        _pending(design.id).isNotEmpty) {
      return null;
    }
    final previous = _deletions[design.id];
    final target = ResourceDeletionTarget(
        designId: design.id,
        designName: design.name,
        position: position,
        resource: resource);
    if (previous != null &&
        (previous.unresolved || previous.receipt != null) &&
        !target.sameResource(previous.target)) {
      return null;
    }
    return target;
  }

  bool _matchesDeletion(ResourceDeletionTarget target,
          {bool selection = false}) =>
      !isClosed &&
      !_grid.isClosed &&
      state.active?.id == target.designId &&
      state.active?.name == target.designName &&
      (!selection || _grid.state.selected == target.position) &&
      _grid.state.resources[target.position] == target.resource;

  bool _matchesDeletionRead(PersistedResource current,
      ResourceDeletionTarget target, StorageDeletion? receipt) {
    final canonical = PlacedResource.fromPersisted(current,
        localKey: target.resource.localKey);
    // A failed operation persists its receipt without replacing the retained
    // grid snapshot. Only that exact known receipt may differ from the snapshot.
    return current.position == target.position &&
        canonical.sameSavedContent(target.resource) &&
        canonical.deployment == target.resource.deployment &&
        canonical.deletion == receipt;
  }

  void _publishDeletion(ResourceDeletionState operation) {
    _deletions[operation.target!.designId] = operation;
    if (!isClosed && state.active?.id == operation.target!.designId) {
      _emitDeletion(operation);
    }
  }

  Future<void> _deleteResource(
      ResourceDeletionTarget target, ResourceDeletionAction action) async {
    if (state.pending ||
        state.modalOpen ||
        !_matchesDeletion(target, selection: true) ||
        _pending(target.designId).isNotEmpty ||
        target.blockedReason != null) {
      return;
    }
    final previous = _deletions[target.designId];
    if (previous != null &&
        (previous.unresolved || previous.receipt != null) &&
        !target.sameResource(previous.target)) {
      return;
    }
    var receipt =
        target.sameResource(previous?.target) ? previous?.receipt : null;
    receipt ??= target.resource.deletion;
    final operationId = receipt?.id ??
        (target.sameResource(previous?.target)
            ? previous?.operationId
            : null) ??
        newResourceId();
    final recovery = action == ResourceDeletionAction.reconcile;
    if (previous?.unresolved == true && !recovery) {
      return;
    }
    if (!target.local && _resources == null) {
      return;
    }
    _publishDeletion(ResourceDeletionState(
        status: ResourceDeletionStatus.inProgress,
        target: target,
        operationId: operationId,
        receipt: receipt,
        message: 'Deleting…'));
    var acknowledged = false;
    try {
      if (!target.local) {
        if (target.remote || receipt != null) {
          if (recovery) {
            receipt = await _resources!
                .checkDeletion(target, operationId, receipt: receipt);
            if (!receipt.succeeded) {
              receipt = await _resources.checkDeletion(target, operationId,
                  receipt: receipt, reconcile: true);
            }
          } else {
            final current = await _resources!.getById(
                target.designId, target.resource.id!,
                rows: _grid.state.rows, cols: _grid.state.cols);
            if (!_matchesDeletion(target, selection: true) ||
                !_matchesDeletionRead(current, target, receipt)) {
              throw const ResourceFailure(
                  'The resource changed. Reopen the Design and confirm again.');
            }
            receipt = await _resources.deleteBucket(target, operationId,
                consent: true,
                action: receipt == null
                    ? ResourceDeletionAction.delete
                    : ResourceDeletionAction.retry,
                receipt: receipt,
                requestId: receipt == null ? null : newResourceId());
          }
          if (!receipt.succeeded) {
            final unresolved =
                receipt.status == 'unknown' || receipt.status == 'pending';
            _publishDeletion(ResourceDeletionState(
                status: unresolved
                    ? ResourceDeletionStatus.reconciliationRequired
                    : ResourceDeletionStatus.failed,
                target: target,
                operationId: operationId,
                receipt: receipt,
                message: '${receipt.message} '
                    '${unresolved ? "Check deletion before retrying." : "Placement retained. Review before a deliberate retry."}'));
            return;
          }
          acknowledged = true;
        } else if (!recovery) {
          final current = await _resources!.getById(
              target.designId, target.resource.id!,
              rows: _grid.state.rows, cols: _grid.state.cols);
          if (!_matchesDeletion(target, selection: true) ||
              PlacedResource.fromPersisted(current,
                      localKey: target.resource.localKey) !=
                  target.resource) {
            throw const ResourceFailure(
                'The resource changed. Reopen the Design and confirm again.');
          }
          await _resources.deleteUnprovisioned(target);
          acknowledged = true;
        }
        // A verified fresh Design read is required even after a 204/receipt.
        await _repository.getById(target.designId);
        final rows = await _read(target.designId);
        if (rows.any((r) => r.id == target.resource.id)) {
          if (recovery && !target.remote && receipt == null) {
            _publishDeletion(ResourceDeletionState(
                status: ResourceDeletionStatus.failed,
                target: target,
                operationId: operationId,
                message:
                    'The saved resource still exists. No cloud command was sent. Review and confirm a new conditional removal.'));
            return;
          }
          throw const ResourceFailure(
              'Deletion is not confirmed. The placement is retained.',
              ambiguous: true);
        }
        if (_matchesDeletion(target)) {
          _verifyBaseline(rows, replacing: {target.resource.id!});
        }
      }
      if (!_matchesDeletion(target)) {
        throw const ResourceFailure(
            'Deletion completed for the original resource. Open its Design to refresh; the current grid was preserved.',
            ambiguous: true);
      }
      final applied = ApplyResourceDeletion(target);
      _grid.add(applied);
      if (!await applied.applied.future) {
        throw const ResourceFailure(
            'The tile changed. Open the Design to refresh.',
            ambiguous: true);
      }
      if (!_grid.isClosed && !isClosed && state.active?.id == target.designId) {
        if (_confirmed?[target.position]?.id == target.resource.id &&
            !target.local) {
          _confirmed =
              Map.unmodifiable({...?_confirmed}..remove(target.position));
        }
        _saveProblem = null;
        _publishDeletion(ResourceDeletionState(
            status: ResourceDeletionStatus.succeeded,
            target: target,
            operationId: operationId,
            message: target.local
                ? 'Local resource removed.'
                : 'Resource deletion confirmed.'));
      }
    } on Exception catch (error) {
      final failure = error is ResourceFailure
          ? error
          : const ResourceFailure('Deletion could not be verified.',
              ambiguous: true);
      final unresolved = failure.ambiguous || acknowledged || recovery;
      _publishDeletion(ResourceDeletionState(
          status: unresolved
              ? ResourceDeletionStatus.reconciliationRequired
              : ResourceDeletionStatus.failed,
          target: target,
          operationId: operationId,
          receipt: receipt,
          message:
              '${failure.message}${unresolved ? " Check deletion; no automatic retry was sent." : " Placement retained."}'));
    } finally {
      if (!isClosed) _feedback();
    }
  }
}
