import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';
import '../helpers/recording_observer.dart';

const _watch = OperationRequest(
  OperationInfo(operationId: 'watch', method: 'GET', pathTemplate: '/w'),
  streamStatuses: {200, 204},
);

/// An interceptor made of a function.
final class _Link implements Interceptor {
  const _Link(this._intercept);

  final Future<CallOutcome> Function(Exchange x, Next next) _intercept;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) => _intercept(x, next);
}

/// Answers the requests in order with [answers]; the last one repeats.
FakeTransport _answers(List<TransportResponse> answers) {
  var next = 0;
  return FakeTransport(
    (_) => answers[next < answers.length - 1 ? next++ : next],
  );
}

TransportResponse _events(String text) =>
    FakeTransport.response(text, 200, 'text/event-stream');

TransportResponse _status(int status) =>
    FakeTransport.response('', status, 'text/plain');

String _describe(SseItem<String> item) => switch (item) {
  SseEvent(:final data) => 'event $data',
  SseDecodeError() => 'decode error',
  SseReconnecting(:final attempt) => 'reconnecting $attempt',
  SseReconnected(:final attempt) => 'reconnected $attempt',
  SseDisconnected() => 'end',
};

/// The items of a [_watch] stream through [transport] and [interceptors].
Future<List<String>> _items(
  FakeTransport transport,
  List<Interceptor> interceptors, {
  SseReconnection reconnection = .on,
}) async {
  final result =
      await ClientPipeline(
        transport: transport,
        interceptors: interceptors,
      ).openEvents<String, Never>(
        _watch,
        (m) => m.data,
        (r) => r.undocumented(),
        call: CallOptions(sse: SseOptions(wait: (_) async {})),
        reconnection: reconnection,
      );
  final stream = (result as Success<Stream<SseItem<String>>, Never>).data;
  return [for (final item in await stream.toList()) _describe(item)];
}

void main() {
  test('every reconnection passes the interceptors', () async {
    var calls = 0;
    await _items(
      _answers([_events('data: a\n\n'), _events('data: b\n\n'), _status(204)]),
      [
        _Link((x, next) {
          calls++;
          return next(x.request);
        }),
      ],
    );
    expect(calls, 3);
  });

  test('an onAttempt change runs on every reconnection', () async {
    var token = 0;
    final transport = _answers([
      _events('data: a\n\n'),
      _events('data: b\n\n'),
      _status(204),
    ]);
    await _items(transport, [
      _Link((x, next) {
        x.onAttempt((r) => r.withHeader('authorization', 'Bearer ${++token}'));
        return next(x.request);
      }),
    ]);
    expect(
      [for (final r in transport.requests) r.headers['authorization']],
      [
        ['Bearer 1'],
        ['Bearer 2'],
        ['Bearer 3'],
      ],
    );
  });

  test('a refresh-on-401 interceptor reopens a stream', () async {
    var token = 'old';
    final transport = _answers([
      _events('data: a\n\n'),
      _status(401),
      _events('data: b\n\n'),
      _status(204),
    ]);
    final items = await _items(transport, [
      _Link((x, next) async {
        x.onAttempt((r) => r.withHeader('authorization', token));
        final outcome = await next(x.request);
        if (outcome.statusCode != 401) return outcome;
        token = 'new';
        return next(x.request);
      }),
    ]);
    expect(items, [
      'event a',
      'reconnecting 1',
      'reconnected 1',
      'event b',
      'reconnecting 1',
      'end',
    ]);
    expect(transport.requests[2].headers['authorization'], ['new']);
  });

  test('observers see events, not bytes', () async {
    final observer = RecordingObserver();
    await _items(
      _answers([_events('data: a\n\ndata: b\n\n')]),
      [
        _Link((x, next) {
          x.tap((_) => observer);
          return next(x.request);
        }),
      ],
      reconnection: .off,
    );
    expect(observer.log, [
      'head 200',
      'event message',
      'event message',
      'done',
    ]);
  });
}
