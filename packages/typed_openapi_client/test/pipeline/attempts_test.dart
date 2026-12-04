import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _upload = OperationInfo(
  operationId: 'upload',
  method: 'POST',
  pathTemplate: '/files',
);

/// An interceptor made of a function.
final class _Link implements Interceptor {
  const _Link(this._intercept);

  final Future<CallOutcome> Function(Exchange x, Next next) _intercept;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) => _intercept(x, next);
}

/// Sends the request twice and returns the second outcome.
final _twice = _Link((x, next) async {
  await next(x.request);
  return next(x.request);
});

Future<Result<Object?, Never>> _send(
  ClientPipeline pipeline,
  Object? body, {
  String? contentType,
  CallOptions? call,
}) => pipeline.send(
  OperationRequest(_upload, body: body, contentType: contentType),
  (r) => r.success(null),
  call: call,
);

void main() {
  test('a retrying interceptor re-encodes the body on every attempt', () async {
    final transport = FakeTransport.json(200, null);
    final body = MultipartBody([
      MultipartPart.file(
        'file',
        FileUpload.bytes(Uint8List.fromList([1, 2, 3]), filename: 'a.bin'),
      ),
    ]);
    await _send(
      ClientPipeline(
        transport: transport,
        interceptors: [_twice],
        boundary: () => 'b',
      ),
      body,
      contentType: 'multipart/form-data',
    );
    expect(transport.bodies, hasLength(2));
    expect(transport.bodies.first, isNotEmpty);
    expect(transport.bodies.last, transport.bodies.first);
  });

  test('a second attempt with a one-shot body throws StateError', () {
    final body = FileUpload.stream(
      Stream.value(Uint8List.fromList([1])),
      length: 1,
    );
    expect(
      _send(
        ClientPipeline(
          transport: FakeTransport.json(200, null),
          interceptors: [_twice],
        ),
        body,
        contentType: 'application/octet-stream',
      ),
      throwsStateError,
    );
  });

  test('progress counts per attempt', () async {
    final counts = <int>[];
    await _send(
      ClientPipeline(
        transport: FakeTransport.json(200, null),
        interceptors: [_twice],
      ),
      Uint8List(3000),
      contentType: 'application/octet-stream',
      call: CallOptions(onSendProgress: (count, _) => counts.add(count)),
    );
    expect(counts.where((count) => count == 3000), hasLength(2));
    expect(counts.reduce((a, b) => a > b ? a : b), 3000);
  });

  test('an onAttempt change reads its value at send time', () async {
    var token = 1;
    final transport = FakeTransport.json(200, null);
    final auth = _Link((x, next) {
      x.onAttempt(
        (request) => request.withHeader('Authorization', 'Bearer $token'),
      );
      return next(x.request);
    });
    final retry = _Link((x, next) async {
      await next(x.request);
      token = 2;
      return next(x.request);
    });
    await _send(
      ClientPipeline(transport: transport, interceptors: [retry, auth]),
      null,
    );
    expect(
      transport.requests.map((r) => FakeTransport.header(r, 'authorization')),
      ['Bearer 1', 'Bearer 2'],
    );
  });

  test('an outcome counts the bytes of its attempt', () async {
    late CallOutcome seen;
    await _send(
      ClientPipeline(
        transport: FakeTransport.json(200, {'a': 1}),
        interceptors: [
          _Link((x, next) async => seen = await next(x.request)),
        ],
      ),
      Uint8List(10),
      contentType: 'application/octet-stream',
    );
    expect(seen.statusCode, 200);
    expect(seen.bytesOut, 10);
    expect(seen.bytesIn, '{"a":1}'.length);
    expect(seen.headers['content-type'], ['application/json']);
  });
}
