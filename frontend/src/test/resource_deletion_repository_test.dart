import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:blacksmith_front/data/repositories/resource_repository.dart';
import 'package:blacksmith_front/domain/models/resource_deletion.dart';
import 'package:blacksmith_front/domain/models/placed_resource.dart';
import 'resource_deletion_test.dart' as fixture;
import 'design_persistence_test.dart' as ids;

const operation = '42345678-1234-1234-1234-123456789abc';
ResourceDeletionTarget target({bool cloud = true}) => ResourceDeletionTarget(
    designId: ids.id,
    designName: 'Test',
    position: ids.pos,
    resource: PlacedResource.fromPersisted(
        fixture.record(cloud: cloud ? fixture.deployment : null)));
Map<String, Object?> body(
        {String status = 'succeeded', String code = 'bucket_deleted'}) =>
    {
      'id': operation,
      'resourceId': ids.rid,
      'designId': ids.id,
      'resourceRevision': 1,
      'projectId': 'example-project-123',
      'bucketName': 'original-bucket',
      'location': 'europe-west9',
      'status': status,
      'code': code,
    };

void main() {
  test(
      'cloud delete sends scoped frozen identity, consent, revision and no body',
      () async {
    var calls = 0;
    final repository = ResourceRepository(
        baseUrl: 'http://localhost:5100',
        client: MockClient((request) async {
          calls++;
          expect(request.method, 'PUT');
          expect(request.url.path,
              '/designs/${ids.id}/resources/${ids.rid}/deletions/$operation');
          expect(request.headers['X-Blacksmith-Delete-Consent'], 'true');
          expect(request.headers['If-Match'], fixture.tag);
          expect(request.body, isEmpty);
          return http.Response(jsonEncode(body()), 200);
        }));
    addTearDown(repository.close);
    expect(
        (await repository.deleteBucket(target(), operation, consent: true))
            .succeeded,
        true);
    expect(calls, 1);
  });
  test('missing consent dispatches nothing', () async {
    var calls = 0;
    final repository = ResourceRepository(
        baseUrl: 'http://localhost:5100',
        client: MockClient((request) async {
          calls++;
          return http.Response('{}', 500);
        }));
    addTearDown(repository.close);
    await expectLater(
        repository.deleteBucket(target(), operation, consent: false),
        throwsA(isA<ResourceFailure>()));
    expect(calls, 0);
  });
  for (final status in ['failed', 'unknown', 'pending']) {
    test('HTTP 200 $status is not successful deletion', () async {
      final repository = ResourceRepository(
          baseUrl: 'http://localhost:5100',
          client: MockClient((request) async => http.Response(
              jsonEncode(body(status: status, code: 'provider_timeout')),
              200)));
      addTearDown(repository.close);
      final receipt =
          await repository.deleteBucket(target(), operation, consent: true);
      expect(receipt.status, status);
      expect(receipt.succeeded, false);
    });
  }
  for (final field in [
    'id',
    'designId',
    'resourceId',
    'resourceRevision',
    'bucketName',
    'code'
  ]) {
    test(
        'invalid $field in a successful response is ambiguous and never retried',
        () async {
      var calls = 0;
      final response = body()
        ..[field] = field == 'resourceRevision'
            ? 2
            : field == 'code'
                ? 'verified'
                : 'wrong';
      final repository = ResourceRepository(
          baseUrl: 'http://localhost:5100',
          client: MockClient((request) async {
            calls++;
            return http.Response(jsonEncode(response), 200);
          }));
      addTearDown(repository.close);
      await expectLater(
          repository.deleteBucket(target(), operation, consent: true),
          throwsA(isA<ResourceFailure>()
              .having((e) => e.ambiguous, 'ambiguous', true)));
      expect(calls, 1);
    });
  }
  test(
      'unprovisioned deletion uses conditional scoped DELETE; remote target is refused',
      () async {
    var calls = 0;
    final repository = ResourceRepository(
        baseUrl: 'http://localhost:5100',
        client: MockClient((request) async {
          calls++;
          expect(request.method, 'DELETE');
          expect(request.url.path, '/designs/${ids.id}/resources/${ids.rid}');
          expect(request.headers['If-Match'], fixture.tag);
          return http.Response('', 204);
        }));
    addTearDown(repository.close);
    await repository.deleteUnprovisioned(target(cloud: false));
    await expectLater(repository.deleteUnprovisioned(target()),
        throwsA(isA<ResourceFailure>()));
    expect(calls, 1);
  });
  test('read and reconcile never submit a new bucket deletion', () async {
    final methods = <String>[];
    final repository = ResourceRepository(
        baseUrl: 'http://localhost:5100',
        client: MockClient((request) async {
          methods.add(request.method);
          expect(request.headers.containsKey('X-Blacksmith-Delete-Consent'),
              false);
          expect(request.url.path.endsWith('/reconcile'),
              request.method == 'POST');
          return http.Response(jsonEncode(body()), 200);
        }));
    addTearDown(repository.close);
    await repository.checkDeletion(target(), operation);
    await repository.checkDeletion(target(), operation, reconcile: true);
    expect(methods, ['GET', 'POST']);
  });
  test('canonical aggregate reads hydrate the durable deletion receipt',
      () async {
    final repository = ResourceRepository(
        baseUrl: 'http://localhost:5100',
        client: MockClient((request) async => http.Response(
            jsonEncode({
              'id': ids.rid,
              'designId': ids.id,
              'resourceTypeId': ids.catalogId,
              'name': 'Cloud Storage',
              'type': 'gcp.storage.bucket',
              'x': ids.pos.col,
              'y': ids.pos.row,
              'revision': 1,
              'configuration': null,
              'configurationState': 'absent',
              'deletion': body(status: 'failed', code: 'bucket_not_empty')
            }),
            200,
            headers: {'etag': fixture.tag})));
    addTearDown(repository.close);
    final record = await repository.getById(ids.id, ids.rid);
    expect(record.deletion!.id, operation);
    expect(record.deletion!.succeeded, false);
    expect(record.deletion!.bucketName, 'original-bucket');
  });
}
