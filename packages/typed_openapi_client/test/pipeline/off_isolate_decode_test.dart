@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/pipeline/decode_worker_error.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';
import '../helpers/gated_transport.dart';
import '../helpers/pets_api.dart';

const _info = OperationInfo(
  operationId: 'getPets',
  method: 'GET',
  pathTemplate: '/pets',
);

/// A JSON list of about [bytes] bytes, whose strings hold [text].
List<int> _body(int bytes, {String text = 'x'}) {
  final item = '"$text$text$text$text"';
  final count = bytes ~/ (utf8.encode(item).length + 1);
  return utf8.encode('[${List.filled(count, item).join(',')}]');
}

/// The response of [chunks], with a `Content-Length` when [length] is set.
TransportResponse _response(List<List<int>> chunks, {int? length}) =>
    TransportResponse(
      statusCode: 200,
      headers: {
        'content-type': const ['application/json'],
        'content-length': ?(length == null ? null : ['$length']),
      },
      body: Stream.fromIterable(chunks),
    );

Future<Result<T, Never>> _send<T>(
  ClientTransport transport,
  Result<T, Never> Function(RawResponse response) decode, {
  CallOptions? call,
}) => ClientPipeline(
  transport: transport,
).send(const OperationRequest(_info), decode, call: call);

String? _isolateName(RawResponse _) => Isolate.current.debugName;

void main() {
  test('a large body is decoded in another isolate', () async {
    final result = await _send(
      FakeTransport((_) => _response([_body(300000)])),
      (r) => r.success(_isolateName(r)),
    );
    final name = (result as Success<String?, Never>).data;
    expect(name, isNot(Isolate.current.debugName));
  });

  test('a body below the limit is decoded on main', () async {
    final body = _body(1024);
    final result = await _send(
      FakeTransport((_) => _response([body], length: body.length)),
      (r) => r.success(_isolateName(r)),
    );
    expect((result as Success<String?, Never>).data, Isolate.current.debugName);
  });

  test('a compressed body is decoded in another isolate whatever its '
      'Content-Length says', () async {
    // dart:io keeps the compressed length while it hands out the unzipped
    // bytes, so the length says nothing about the size to parse.
    final body = _body(300000);
    final result = await _send(
      FakeTransport(
        (_) => TransportResponse(
          statusCode: 200,
          headers: const {
            'content-type': ['application/json'],
            'content-encoding': ['gzip'],
            'content-length': ['1000'],
          },
          body: Stream.value(body),
        ),
      ),
      (r) => r.success(_isolateName(r)),
    );
    expect(
      (result as Success<String?, Never>).data,
      isNot(Isolate.current.debugName),
    );
  });

  test(
    'a multi-byte character split across chunks decodes in the isolate',
    () async {
      final body = _body(300000, text: 'ї😀');
      final result = await _send(
        FakeTransport(
          (_) => _response([
            for (final byte in body) [byte],
          ]),
        ),
        (r) => r.success(r.body),
      );
      expect(
        (result as Success<Object?, Never>).data,
        jsonDecode(utf8.decode(body)),
      );
    },
  );

  test('a cancel in the middle of the body is Cancelled and the next call '
      'works', () async {
    final body = _body(300000);
    final half = body.length ~/ 2;
    final rest = Completer<void>();
    final transport = GatedTransport((request, index) async {
      if (index > 0) return _response([body]);
      final chunks = StreamController<List<int>>();
      chunks.add(body.sublist(0, half));
      unawaited(
        rest.future.then((_) {
          chunks.add(body.sublist(half));
          return chunks.close();
        }),
      );
      return TransportResponse(
        statusCode: 200,
        headers: const {
          'content-type': ['application/json'],
        },
        body: chunks.stream,
      );
    });
    final pipeline = ClientPipeline(transport: transport);
    final cancel = CancelSignal();
    final first = pipeline.send<Object?, Never>(
      const OperationRequest(_info),
      (r) => r.success(r.body),
      call: CallOptions(cancel: cancel),
    );
    await transport.started(0);
    await pumpEventQueue();
    cancel.cancel('stop');
    expect(await first, isA<Cancelled<Object?, Never>>());
    final second = await pipeline.send<Object?, Never>(
      const OperationRequest(_info),
      (r) => r.success(r.body),
    );
    expect(second, isA<Success<Object?, Never>>());
  });

  test('invalid JSON in the isolate is a DecodeError', () async {
    final result = await _send(
      FakeTransport(
        (_) => _response([
          [..._body(300000), 0x7d],
        ]),
      ),
      (r) => r.success(r.body),
    );
    expect(result, isA<DecodeError<Object?, Never>>());
  });

  test('a decoder Error in the isolate is thrown in main', () {
    expect(
      _send<Never>(
        FakeTransport((_) => _response([_body(300000)])),
        (r) => throw TypeError(),
      ),
      throwsA(isA<DecodeWorkerError>()),
    );
  });

  test('the generated decoders of the pets client can be sent', () async {
    final pet = jsonEncode({
      'id': 1,
      'name': 'Rex',
      'bornAt': '2020-01-01T00:00:00Z',
      'tags': [
        for (var i = 0; i < 20000; i++) {'name': 'tag $i'},
      ],
    });
    final result = await PetsApi(
      FakeTransport((_) => _response([utf8.encode(pet)])),
    ).getPetById(petId: 1);
    expect((result as Success<Pet, ApiError>).data.tags, hasLength(20000));
  });
}
