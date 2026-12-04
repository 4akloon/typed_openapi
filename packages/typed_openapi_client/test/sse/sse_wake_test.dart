import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _watch = OperationRequest(
  OperationInfo(operationId: 'watch', method: 'GET', pathTemplate: '/w'),
  streamStatuses: {200, 204},
);

typedef _Answer = TransportResponse Function(TransportRequest request);

/// An event-stream response with [text] that then closes.
TransportResponse _stream(String text) =>
    FakeTransport.response(text, 200, 'text/event-stream');

/// An event-stream response with [text] that stays open.
TransportResponse _open(String text) => TransportResponse(
  statusCode: 200,
  headers: {
    'content-type': ['text/event-stream'],
  },
  body: (StreamController<List<int>>()..add(utf8.encode(text))).stream,
);

TransportResponse _status(int status) => FakeTransport.response('', status);

TransportResponse _refused(TransportRequest request) =>
    throw const TransportException(.connection, 'refused');

/// Answers the requests in order with [answers]; the last one repeats.
FakeTransport _answers(List<_Answer> answers) {
  var next = 0;
  return FakeTransport(
    (request) => answers[next < answers.length - 1 ? next++ : next](request),
  );
}

String _describe(SseItem<String> item) => switch (item) {
  SseEvent(:final data) => 'event $data',
  SseDecodeError() => 'decode error',
  SseReconnecting(:final attempt, :final delay, :final cause) =>
    'reconnecting $attempt after ${delay.inMilliseconds}ms'
        '${cause == null ? '' : ' ($cause)'}',
  SseReconnected(:final attempt) => 'reconnected $attempt',
  SseDisconnected() => 'end',
};

/// Opens a reconnecting [_watch] stream and collects its items.
Future<(List<String>, StreamSubscription<SseItem<String>>, Future<void>)>
_listen(ClientTransport transport, SseOptions sse) async {
  final result = await ClientPipeline(transport: transport)
      .openEvents<String, Never>(
        _watch,
        (m) => m.data,
        (r) => r.undocumented(),
        call: CallOptions(sse: sse),
        reconnection: .on,
      );
  final items = <String>[];
  final done = Completer<void>();
  // ignore: cancel_subscriptions, returned to the test, which ends or cancels it.
  final subscription = (result as Success<Stream<SseItem<String>>, Never>).data
      .listen((item) => items.add(_describe(item)), onDone: done.complete);
  return (items, subscription, done.future);
}

/// Waits until [items] holds [item].
Future<void> _until(List<String> items, String item) async {
  while (!items.contains(item)) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

void main() {
  test('wakeUp cuts a backoff wait short and resets the attempts', () {
    fakeAsync((async) {
      final wake = SseWake();
      final transport = _Direct([
        (_) => _stream('data: a\n\n'),
        _refused,
        _refused,
        _refused,
        (_) => _stream('data: b\n\n'),
        (_) => _status(204),
      ]);
      late final List<String> items;
      _listen(
        transport,
        SseOptions(wake: wake, delay: const Duration(milliseconds: 7500)),
      ).then((opened) => items = opened.$1);
      async.elapse(const Duration(milliseconds: 7500 + 15000));
      expect(items.last, 'reconnecting 3 after 30000ms (${_refusal()})');
      wake.wakeUp();
      async.flushMicrotasks();
      expect(transport.sent, 4);
      expect(items.last, 'reconnecting 1 after 7500ms (${_refusal()})');
      async.elapse(const Duration(milliseconds: 7500));
      expect(items.sublist(items.length - 3), [
        'reconnected 1',
        'event b',
        'reconnecting 1 after 7500ms',
      ]);
    });
  });

  test('wakeUp drops a connection silent for longer than given', () async {
    final wake = SseWake();
    final transport = _answers([
      (_) => _open('id: 5\ndata: a\n\n'),
      (_) => _stream('data: b\n\n'),
      (_) => _status(204),
    ]);
    final (items, _, done) = await _listen(
      transport,
      SseOptions(wake: wake, wait: (_) async {}),
    );
    await _until(items, 'event a');
    await Future<void>.delayed(const Duration(milliseconds: 30));
    wake.wakeUp(dropIfSilentFor: const Duration(milliseconds: 10));
    await done;
    expect(items, [
      'event a',
      'reconnecting 1 after 0ms',
      'reconnected 1',
      'event b',
      'reconnecting 1 after 1000ms',
      'end',
    ]);
    expect(FakeTransport.header(transport.requests[1], 'Last-Event-ID'), '5');
  });

  test(
    'wakeUp keeps a connection that heard a chunk within the limit',
    () async {
      final wake = SseWake();
      final transport = _answers([(_) => _open('data: a\n\n')]);
      final (items, subscription, _) = await _listen(
        transport,
        SseOptions(wake: wake, wait: (_) async {}),
      );
      await _until(items, 'event a');
      wake.wakeUp(dropIfSilentFor: const Duration(minutes: 1));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(items, ['event a']);
      expect(transport.requests, hasLength(1));
      await subscription.cancel();
    },
  );

  test(
    'reconnectNow drops the connection and reconnects without delay',
    () async {
      final wake = SseWake();
      final transport = _answers([
        (_) => _open('id: 7\ndata: a\n\n'),
        _refused,
        (_) => _stream('data: b\n\n'),
        (_) => _status(204),
      ]);
      final (items, _, done) = await _listen(
        transport,
        SseOptions(wake: wake, maxAttempts: 1, wait: (_) async {}),
      );
      await _until(items, 'event a');
      wake.reconnectNow();
      await done;
      expect(items.take(5), [
        'event a',
        'reconnecting 1 after 0ms',
        'reconnecting 1 after 1000ms (${_refusal()})',
        'reconnected 1',
        'event b',
      ]);
      expect(
        FakeTransport.header(transport.requests[1], 'Last-Event-ID'),
        '7',
      );
    },
  );

  test('a wake with no open stream does nothing', () {
    final wake = SseWake()
      ..wakeUp(dropIfSilentFor: Duration.zero)
      ..reconnectNow();
    expect(wake.openStreams, 0);
  });

  test('a closed stream no longer listens to the wake', () async {
    final wake = SseWake();
    final transport = _answers([
      (_) => _stream('data: a\n\n'),
      (_) => _status(204),
    ]);
    final (_, _, done) = await _listen(
      transport,
      SseOptions(wake: wake, wait: (_) async {}),
    );
    await done;
    expect(wake.openStreams, 0);
    wake.reconnectNow();
    expect(transport.requests, hasLength(2));
  });
}

/// The text of the cause of a refused connection.
String _refusal() =>
    const TransportException(.connection, 'refused').toString();

/// Answers in order with nothing between the response and the client: under
/// `fakeAsync` the cancel wrapper of [FakeTransport] completes a future
/// outside the fake zone.
final class _Direct implements ClientTransport {
  _Direct(this._answers);

  final List<_Answer> _answers;

  /// How many requests were sent.
  int sent = 0;

  @override
  Future<TransportResponse> send(TransportRequest request) async =>
      _answers[sent < _answers.length - 1 ? sent++ : sent](request);
}
