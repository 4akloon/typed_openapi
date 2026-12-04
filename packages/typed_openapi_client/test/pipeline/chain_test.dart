import 'dart:async';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/pipeline/chain.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/recording_terminal.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets',
);

CallRequest _request({CancelSignal? cancel}) => CallRequest(
  operation: _info,
  method: 'GET',
  target: '/pets',
  cancel: cancel,
);

/// An interceptor made of a function.
final class _Link implements Interceptor {
  const _Link(this._intercept);

  final Future<CallOutcome> Function(Exchange x, Next next) _intercept;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) => _intercept(x, next);
}

CallRequest _same(CallRequest request) => request;

CallRequest _other(CallRequest request) => request;

void main() {
  test('interceptors run in list order, outermost first', () async {
    final order = <String>[];
    _Link named(String name) => _Link((x, next) async {
      order.add(name);
      final outcome = await next(x.request);
      order.add('${name}2');
      return outcome;
    });
    await Chain([named('a'), named('b')], RecordingTerminal()).run(_request());
    expect(order, ['a', 'b', 'b2', 'a2']);
  });

  test('a registration lives in its next call and below it', () async {
    final terminal = RecordingTerminal();
    await Chain([
      _Link((x, next) {
        x.onAttempt(_same);
        return next(x.request);
      }),
      _Link((x, next) async {
        x.onAttempt(_other);
        await next(x.request);
        return next(x.request);
      }),
    ], terminal).run(_request());
    expect(terminal.changes, [
      [_same, _other],
      [_same, _other],
    ]);
  });

  test("a retry from an outer link does not repeat an inner link's "
      'registrations', () async {
    final terminal = RecordingTerminal();
    await Chain([
      _Link((x, next) async {
        await next(x.request);
        return next(x.request);
      }),
      _Link((x, next) {
        x.onAttempt(_other);
        return next(x.request);
      }),
    ], terminal).run(_request());
    expect(terminal.changes, [
      [_other],
      [_other],
    ]);
  });

  test('an Exception thrown by an interceptor is a failure outcome', () async {
    late CallOutcome seen;
    await Chain([
      _Link((x, next) async => seen = await next(x.request)),
      _Link((x, next) => throw const FormatException('bad')),
    ], RecordingTerminal()).run(_request());
    final failure = seen.result as TransportError<Object?, Object?>;
    expect(failure.exception.kind, TransportExceptionKind.other);
    expect(failure.exception.cause, isA<FormatException>());
  });

  test(
    'a TransportException thrown by an interceptor keeps its kind',
    () async {
      final outcome = await Chain([
        _Link((x, next) => throw const TransportException(.timeout, 'slow')),
      ], RecordingTerminal()).run(_request());
      final failure = outcome.result as TransportError<Object?, Object?>;
      expect(failure.exception.kind, TransportExceptionKind.timeout);
    },
  );

  test('an Error thrown by an interceptor reaches the caller', () {
    expect(
      Chain([
        _Link((x, next) => next(x.request)),
        _Link((x, next) => throw StateError('bug')),
      ], RecordingTerminal()).run(_request()),
      throwsStateError,
    );
  });

  test('wait ends early when the request is cancelled', () async {
    final cancel = CancelSignal();
    await Chain([
      _Link((x, next) async {
        final waiting = x.wait(const Duration(hours: 1));
        cancel.cancel();
        await waiting;
        return next(x.request);
      }),
    ], RecordingTerminal()).run(_request(cancel: cancel));
  }, timeout: const Timeout(Duration(seconds: 5)));

  test('respond answers without reaching the transport', () async {
    final terminal = RecordingTerminal();
    final outcome = await Chain([
      _Link((x, next) => next.respond(503)),
    ], terminal).run(_request());
    expect(outcome.statusCode, 503);
    expect(terminal.requests, isEmpty);
  });
}
