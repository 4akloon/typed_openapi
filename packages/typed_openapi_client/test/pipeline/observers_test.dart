import 'dart:async';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/pipeline/observer_set.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';
import '../helpers/recording_observer.dart';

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

/// An interceptor that taps every attempt with [open].
_Link _tapping(
  BodyObserver Function(int attempt) open, {
  int limit = 65536,
}) => _Link((x, next) {
  x.tap(open, limit: limit);
  return next(x.request);
});

/// An observer that throws an [Exception] on every call.
final class _Throwing implements BodyObserver {
  @override
  void requestChunk(Uint8List chunk) => throw const FormatException('tap');

  @override
  void responseHead(ResponseHead head) => throw const FormatException('tap');

  @override
  void responseChunk(Uint8List chunk) => throw const FormatException('tap');

  @override
  void event(SseMessage message) => throw const FormatException('tap');

  @override
  void truncated() => throw const FormatException('tap');

  @override
  void done(CallOutcome outcome) => throw const FormatException('tap');
}

Future<Result<Object?, Never>> _send(
  List<Interceptor> interceptors, {
  FakeTransport? transport,
}) =>
    ClientPipeline(
      transport: transport ?? FakeTransport.text(200, 'world', 'text/plain'),
      interceptors: interceptors,
    ).send(
      const OperationRequest(_upload, body: 'hello', contentType: 'text/plain'),
      (r) => r.success(null),
    );

void main() {
  test(
    'an observer sees every request and response chunk, unmodifiable',
    () async {
      final observer = RecordingObserver();
      final transport = FakeTransport.text(200, 'world', 'text/plain');
      await _send([_tapping((_) => observer)], transport: transport);
      expect(observer.requestText, transport.bodies.single);
      expect(observer.responseText, 'world');
      expect(observer.log.first, startsWith('request'));
      expect(observer.log.last, 'done');
      expect(
        () => observer.responseChunks.first[0] = 1,
        throwsUnsupportedError,
      );
    },
  );

  test('an observer opened per attempt', () async {
    final attempts = <int>[];
    final observers = <RecordingObserver>[];
    await _send([
      _Link((x, next) async {
        x.tap((attempt) {
          attempts.add(attempt);
          final observer = RecordingObserver();
          observers.add(observer);
          return observer;
        });
        await next(x.request);
        return next(x.request);
      }),
    ]);
    expect(attempts, [1, 2]);
    for (final observer in observers) {
      expect(observer.log, ['request 5', 'head 200', 'response 5', 'done']);
    }
  });

  test(
    'past its limit an observer gets truncated once and nothing more',
    () async {
      final observer = RecordingObserver();
      await _send(
        [_tapping((_) => observer, limit: 10)],
        transport: FakeTransport.text(200, 'a' * 25, 'text/plain'),
      );
      expect(observer.log, [
        'request 5',
        'head 200',
        'response 10',
        'truncated',
        'done',
      ]);
      expect(observer.responseText, 'a' * 10);
    },
  );

  test('an observer that throws on every chunk is detached and the call goes '
      'on', () async {
    final errors = <Object>[];
    final observer = RecordingObserver();
    final result = await runZonedGuarded(
      () => _send([
        _tapping((_) => _Throwing()),
        _tapping((_) => observer),
      ]),
      (error, _) => errors.add(error),
    );
    expect(errors, hasLength(1));
    expect(observer.requestText, 'hello');
    expect(observer.responseText, 'world');
    expect(result, isA<Success<Object?, Never>>());
  });

  test('with no taps no observer set is opened', () async {
    final before = ObserverSet.opened;
    await _send(const []);
    expect(ObserverSet.opened, before);
  });
}
