import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets/{id}',
);

const _request = OperationRequest(
  _info,
  path: [PathParameter('id', 7)],
  query: [QueryParameter('x', 1)],
);

/// The result of a call answered with [status], [text] and [contentType].
Future<Result<Object?, Object?>> _call(
  int status,
  String text, {
  String contentType = 'application/json',
}) =>
    ClientPipeline(
      transport: FakeTransport(
        (_) => TransportResponse(
          statusCode: status,
          headers: {
            'content-type': [contentType],
          },
          body: Stream.value(utf8.encode(text)),
        ),
      ),
    ).send<Object?, Object?>(
      _request,
      (r) => switch (r.statusCode) {
        200 => r.success(r.jsonObject),
        404 || 500 => r.error(r.jsonObject),
        _ => r.undocumented(),
      },
    );

void _expectRequest(RequestMeta? request) {
  expect(request?.method, 'GET');
  expect(request?.target, '/pets/7?x=1');
  expect(request?.operation.operationId, 'getPet');
}

void main() {
  test('an HttpError carries the raw body and the request', () async {
    final error =
        await _call(404, '{"code":"x"}') as HttpError<Object?, Object?>;
    expect(error.rawBody, {'code': 'x'});
    _expectRequest(error.request);
  });

  test('an UndocumentedStatus carries the request', () async {
    final failure =
        await _call(418, '{}') as UndocumentedStatus<Object?, Object?>;
    _expectRequest(failure.request);
  });

  test(
    'a DecodeError of an error status carries the text and the request',
    () async {
      final error = await _call(500, '<html>') as DecodeError<Object?, Object?>;
      expect(error.rawBody, '<html>');
      _expectRequest(error.request);
    },
  );

  test(
    'a DecodeError decoded in the isolate carries the request',
    () async {
      final error = await _call(200, '[1]') as DecodeError<Object?, Object?>;
      _expectRequest(error.request);
    },
    testOn: 'vm',
  );
}
