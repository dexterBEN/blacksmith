import 'package:equatable/equatable.dart';

/// Durable server receipt. A successful HTTP response may still be uncertain.
class StorageDeletion extends Equatable {
  const StorageDeletion(
      {required this.id,
      required this.resourceId,
      required this.designId,
      required this.resourceRevision,
      required this.projectId,
      required this.bucketName,
      required this.location,
      required this.status,
      required this.code});
  final String id,
      resourceId,
      designId,
      projectId,
      bucketName,
      location,
      status,
      code;
  final int resourceRevision;
  bool get succeeded =>
      status == 'succeeded' &&
      const {'bucket_deleted', 'bucket_absent'}.contains(code);
  String get message => switch (code) {
        'bucket_not_empty' =>
          'The bucket is not empty. Its contents were not removed.',
        'provider_rejected' =>
          'Cloud permissions or bucket protections prevented deletion.',
        'unrelated_bucket' =>
          'Bucket ownership could not be verified. Nothing was deleted.',
        'remote_settings_mismatch' =>
          'The managed bucket settings changed. Review them before retrying.',
        'remote_changed' =>
          'Bucket metadata changed during deletion. Check the operation first.',
        'bucket_still_exists' =>
          'The managed bucket still exists. A deliberate retry is required.',
        'bucket_deleted' ||
        'bucket_absent' =>
          'Bucket deletion or absence was confirmed.',
        _ => 'The cloud outcome needs verification. The placement is retained.',
      };
  @override
  List<Object?> get props => [
        id,
        resourceId,
        designId,
        resourceRevision,
        projectId,
        bucketName,
        location,
        status,
        code
      ];
}
