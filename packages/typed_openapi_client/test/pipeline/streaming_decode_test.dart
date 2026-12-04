import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets',
);

const _json = {
  'content-type': ['application/json'],
};

/// The result of a call whose response has [status], [headers] and a body
/// delivered as [chunks].
Future<Result<Object?, Object?>> _call(
  List<List<int>> chunks, {
  int status = 200,
  Map<String, List<String>> headers = _json,
  ResponseKind responseKind = .json,
}) =>
    ClientPipeline(
      transport: FakeTransport(
        (_) => TransportResponse(
          statusCode: status,
          headers: headers,
          body: Stream.fromIterable(chunks),
        ),
      ),
    ).send<Object?, Object?>(
      OperationRequest(_info, responseKind: responseKind),
      (r) => switch (r.statusCode) {
        200 => r.success(r.body),
        _ => r.error(r.body),
      },
    );

Object? _data(Result<Object?, Object?> result) =>
    (result as Success<Object?, Object?>).data;

void main() {
  test(
    'a JSON body split into one-byte chunks decodes to the same value',
    () async {
      final bytes = utf8.encode('{"name":"ім\'я 😀","n":[1,2.5]}');
      final expected = jsonDecode(utf8.decode(bytes));
      for (var k = 0; k <= bytes.length; k++) {
        final split = [bytes.sublist(0, k), bytes.sublist(k)];
        expect(_data(await _call(split)), expected, reason: 'split at $k');
      }
      final ones = [
        for (final byte in bytes) [byte],
      ];
      expect(_data(await _call(ones)), expected);
    },
  );

  test(
    'a Content-Length smaller than the body still decodes the whole body',
    () async {
      final list = List.generate(50000, (i) => i);
      final data = _data(
        await _call(
          [utf8.encode(jsonEncode(list))],
          headers: {
            ..._json,
            'content-length': ['100'],
          },
        ),
      );
      expect(data, list);
    },
  );

  test('a body without Content-Length decodes', () async {
    expect(_data(await _call([utf8.encode('[1,2]')])), [1, 2]);
  });

  test('an empty JSON body is null', () async {
    expect(_data(await _call(const [])), isNull);
  });

  test(
    'a 2xx body that is not JSON is a DecodeError without raw bytes',
    () async {
      final result = await _call([utf8.encode('<html>')]);
      expect((result as DecodeError<Object?, Object?>).rawBody, isNull);
    },
  );

  test('an error status keeps the text of a body that is not JSON', () async {
    final result = await _call([utf8.encode('<html>')], status: 500);
    expect((result as DecodeError<Object?, Object?>).rawBody, '<html>');
  });

  test('a text operation reads the whole body as before', () async {
    final result = await _call(
      [utf8.encode('he'), utf8.encode('llo')],
      headers: const {
        'content-type': ['text/plain'],
      },
      responseKind: .text,
    );
    expect(_data(result), 'hello');
  });
}
