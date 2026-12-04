import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets/{id}',
);

CallRequest _request({Object? body}) => CallRequest(
  operation: _info,
  method: 'GET',
  target: '/pets/1',
  headers: const {
    'Accept': ['a'],
    'X-Id': ['1'],
  },
  body: body,
);

void main() {
  test('withHeader replaces a header in any case and keeps its place', () {
    final changed = _request().withHeader('x-id', '2');
    expect(changed.headers.keys, ['Accept', 'X-Id']);
    expect(changed.headers, {
      'Accept': ['a'],
      'X-Id': ['2'],
    });
  });

  test('withHeader with null removes the header', () {
    expect(_request().withHeader('X-Id', null).headers, {
      'Accept': ['a'],
    });
  });

  test('withHeader adds a header the request lacks at the end', () {
    expect(_request().withHeader('X-New', 'v').headers.keys, [
      'Accept',
      'X-Id',
      'X-New',
    ]);
  });

  test('a request with a FileUpload.stream body is not replayable', () {
    final body = FileUpload.stream(Stream.value(Uint8List(1)), length: 1);
    expect(_request(body: body).isReplayable, isFalse);
  });

  test('a request with a JsonBody is replayable', () {
    expect(_request(body: JsonBody(1, (v) => v)).isReplayable, isTrue);
  });

  test('copyWith keeps the fields it is not given', () {
    final signal = CancelSignal();
    final request = CallRequest(
      operation: _info,
      method: 'POST',
      target: '/pets/1',
      headers: const {
        'A': ['1'],
      },
      body: 'b',
      contentType: 'text/plain',
      isEventStream: true,
      cancel: signal,
      extra: const {'k': 1},
    );
    final copy = request.copyWith(target: '/pets/2');
    expect(copy.target, '/pets/2');
    expect(copy.operation, _info);
    expect(copy.method, 'POST');
    expect(copy.headers, request.headers);
    expect(copy.body, 'b');
    expect(copy.contentType, 'text/plain');
    expect(copy.isEventStream, isTrue);
    expect(copy.cancel, same(signal));
    expect(copy.extra, request.extra);
  });

  test('copyWith clears the body and the cancel only when asked', () {
    final request = CallRequest(
      operation: _info,
      method: 'POST',
      target: '/',
      body: 'b',
      cancel: CancelSignal(),
    );
    final cleared = request.copyWith(clearBody: true, clearCancel: true);
    expect(cleared.body, isNull);
    expect(cleared.cancel, isNull);
  });
}
