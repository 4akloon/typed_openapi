import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _watch = OperationRequest(
  OperationInfo(operationId: 'watch', method: 'GET', pathTemplate: '/w'),
  streamStatuses: {200, 204},
);

/// An event-stream response with [text] that then closes.
TransportResponse _stream(String text) =>
    FakeTransport.response(text, 200, 'text/event-stream');

TransportResponse _status(int status) =>
    FakeTransport.response('', status, 'text/plain');

/// Answers the requests in order with [answers]; the last one repeats.
FakeTransport _answers(List<TransportResponse> answers) {
  var next = 0;
  return FakeTransport(
    (_) => answers[next < answers.length - 1 ? next++ : next],
  );
}

String _describe(SseItem<String> item) => switch (item) {
  SseEvent(:final data) => 'event $data',
  SseDecodeError() => 'decode error',
  SseReconnecting(:final attempt) => 'reconnecting $attempt',
  SseReconnected(:final attempt) => 'reconnected $attempt',
  SseDisconnected() => 'end',
};

/// The items of a reconnecting [_watch] stream through [transport].
Future<List<String>> _items(FakeTransport transport) async {
  final result = await ClientPipeline(transport: transport)
      .openEvents<String, Never>(
        _watch,
        (m) => m.data,
        (r) => r.undocumented(),
        call: CallOptions(sse: SseOptions(wait: (_) async {})),
        reconnection: .on,
      );
  final stream = (result as Success<Stream<SseItem<String>>, Never>).data;
  return [for (final item in await stream.toList()) _describe(item)];
}

void main() {
  test(
    'a reconnection that opens emits SseReconnected before its first event',
    () async {
      final items = await _items(
        _answers([
          _stream('data: a\n\n'),
          _stream('data: b\n\n'),
          _status(204),
        ]),
      );
      expect(items.take(4), [
        'event a',
        'reconnecting 1',
        'reconnected 1',
        'event b',
      ]);
    },
  );

  test('the first connection emits no SseReconnected', () async {
    final items = await _items(
      _answers([_stream('data: a\n\n'), _status(204)]),
    );
    expect(items.first, 'event a');
    expect(items, isNot(contains(startsWith('reconnected'))));
  });

  test('a failed attempt emits none, the one that opens does', () async {
    final items = await _items(
      _answers([
        _stream('data: a\n\n'),
        _status(503),
        _stream('data: b\n\n'),
        _status(204),
      ]),
    );
    expect(items.take(5), [
      'event a',
      'reconnecting 1',
      'reconnecting 2',
      'reconnected 2',
      'event b',
    ]);
  });
}
