import 'package:equatable/equatable.dart';
import 'grid_position.dart';
import 'placed_resource.dart';
import 'resource_kind.dart';
import 'storage_deletion.dart';

enum ResourceDeletionStatus {
  idle,
  inProgress,
  succeeded,
  failed,
  reconciliationRequired
}

enum ResourceDeletionAction { delete, reconcile, retry }

/// Exact immutable confirmation. Never resolve its target from a later selection.
class ResourceDeletionTarget extends Equatable {
  const ResourceDeletionTarget(
      {required this.designId,
      required this.designName,
      required this.position,
      required this.resource});
  final String designId, designName;
  final GridPos position;
  final PlacedResource resource;
  bool get remote => resource.deployment != null || resource.deletion != null;
  bool get local => resource.id == null;
  bool sameResource(ResourceDeletionTarget? other) =>
      other != null &&
      other.designId == designId &&
      (resource.id != null
          ? resource.id == other.resource.id
          : resource.localKey == other.resource.localKey);
  String? get blockedReason {
    if (local) {
      return resource.deployment == null &&
              resource.deletion == null &&
              resource.designId == null
          ? null
          : 'Resource identity is unresolved.';
    }
    if (resource.kind != ResourceKind.cloudStorage ||
        resource.designId != designId ||
        resource.revision == null ||
        resource.etag == null) {
      return 'A current Cloud Storage identity and revision are required. Open the Design again.';
    }
    if (resource.deletion != null) {
      return null; // Recovery uses the frozen receipt.
    }
    final deployment = resource.deployment;
    if (deployment != null &&
        !(deployment.status == 'succeeded' && deployment.ownershipVerified) &&
        !(deployment.status == 'failed' && deployment.code == 'not_created')) {
      return 'Resolve the deployment and verify ownership in Configure storage before deletion.';
    }
    return null;
  }

  @override
  List<Object?> get props => [designId, designName, position, resource];
}

class ResourceDeletionState extends Equatable {
  const ResourceDeletionState(
      {this.status = ResourceDeletionStatus.idle,
      this.target,
      this.operationId,
      this.receipt,
      this.message = ''});
  final ResourceDeletionStatus status;
  final ResourceDeletionTarget? target;
  final String? operationId;
  final StorageDeletion? receipt;
  final String message;
  bool get pending => status == ResourceDeletionStatus.inProgress;
  bool get unresolved =>
      status == ResourceDeletionStatus.reconciliationRequired;
  @override
  List<Object?> get props => [status, target, operationId, receipt, message];
}

/// Pure confirmation snapshot, shared by the native view and focused tests.
class ResourceDeletionConfirmation {
  ResourceDeletionConfirmation(this.target, this.operation);
  final ResourceDeletionTarget target;
  final ResourceDeletionState operation;
  StorageDeletion? get receipt => target.sameResource(operation.target)
      ? operation.receipt ?? target.resource.deletion
      : target.resource.deletion;
  bool get checks =>
      target.sameResource(operation.target) && operation.unresolved ||
      const {'pending', 'unknown'}.contains(receipt?.status) ||
      receipt?.status == 'failed' &&
          !const {
            'bucket_not_empty',
            'bucket_still_exists',
            'provider_rejected'
          }.contains(receipt?.code);
  ResourceDeletionAction get action => checks
      ? ResourceDeletionAction.reconcile
      : receipt == null
          ? ResourceDeletionAction.delete
          : ResourceDeletionAction.retry;
  String get label => checks
      ? 'Check deletion'
      : receipt == null
          ? (target.remote ? 'Delete Resource' : 'Remove Resource')
          : 'Retry deletion';
  bool matches(ResourceDeletionTarget? current, ResourceDeletionState state) =>
      current == target && state == operation;
  String get description {
    final resource = target.resource;
    final deployment = resource.deployment;
    final kind = switch (resource.kind) {
      ResourceKind.cloudStorage => 'Cloud Storage',
      ResourceKind.computeEngine => 'Compute Engine',
      ResourceKind.cloudVpn => 'Cloud VPN',
      ResourceKind.cloudLoadBalancing => 'Cloud Load Balancing',
    };
    final name = target.local && resource.kind != ResourceKind.cloudStorage
        ? kind
        : resource.name;
    final details = '$kind · $name\n'
        'Design: ${target.designName} (${target.designId})\n'
        'Tile: row ${target.position.row}, column ${target.position.col}'
        '${resource.id == null ? "" : "\nResource: ${resource.id}"}';
    if (checks) {
      return '$details\n\nCheck the original deletion operation. This does not send another bucket deletion.';
    }
    if (target.remote) {
      return '$details\nProject: ${receipt?.projectId ?? deployment?.projectId}\n'
          'Bucket: ${receipt?.bucketName ?? deployment?.bucketName}\n\n'
          'This removes the managed Cloud Storage bucket from Google Cloud and its placement from this design. This action may be irreversible.\n'
          'Empty buckets only. Contents are never purged; provider retention may still apply.';
    }
    return '$details\n\n${target.local ? "Remove this unpublished local placement." : "Delete this saved resource record and its placement."} '
        'No cloud bucket will be deleted.';
  }
}
