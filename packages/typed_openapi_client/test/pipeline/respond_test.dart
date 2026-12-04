import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';
import '../helpers/recording_observer.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets',
);

/// An interceptor that answers every call with a 404 JSON body.
final class _NotFound implements Interceptor {
  const _NotFound();

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) => next.respond(
    404,
    headers: const {
      'content-type': ['application/json'],
    },
    body: Stream.value(utf8.encode('{"code":"x"}')),
  );
}

void main() {
  test('respond runs the generated decoder on the given body', () async {
    final transport = FakeTransport.json(200, null);
    final result =
        await ClientPipeline(
          transport: transport,
          interceptors: const [_NotFound()],
        ).send<Never, Object?>(
          const OperationRequest(_info),
          (r) => switch (r.statusCode) {
            404 => r.error(r.json),
            _ => r.undocumented(),
          },
        );
    final error = result as HttpError<Never, Object?>;
    expect(error.statusCode, 404);
    expect(error.body, {'code': 'x'});
    expect(transport.requests, isEmpty);
  });

  test(
    'respond shows the response to the taps but sends no request chunk',
    () async {
      final observer = RecordingObserver();
      await ClientPipeline(
        transport: FakeTransport.json(200, null),
        interceptors: [_Tapping(observer), const _NotFound()],
      ).send<Never, Object?>(
        const OperationRequest(_info),
        (r) => r.error(r.json),
      );
      expect(observer.log, ['head 404', 'response 12', 'done']);
    },
  );
}

/// An interceptor that taps every attempt with one observer.
final class _Tapping implements Interceptor {
  const _Tapping(this._observer);

  final BodyObserver _observer;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    x.tap((_) => _observer);
    return next(x.request);
  }
}
