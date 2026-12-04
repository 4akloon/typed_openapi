import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';
import '../helpers/gated_transport.dart';
import 'recipes/backoff_429.dart';
import 'recipes/bearer_auth.dart';
import 'recipes/call_timeout.dart';
import 'recipes/curl_logger.dart';
import 'recipes/dedupe.dart';
import 'recipes/fault_injection.dart';
import 'recipes/refresh_on_401.dart';

const _getPet = OperationRequest(
  OperationInfo(operationId: 'getPet', method: 'GET', pathTemplate: '/pet'),
);

/// Sends [_getPet] through [interceptors] and [transport]; a 2xx body is the
/// text, any other status undocumented.
Future<Result<String, Never>> _send(
  ClientTransport transport,
  List<Interceptor> interceptors, {
  OperationRequest request = _getPet,
  CallOptions? call,
}) => ClientPipeline(transport: transport, interceptors: interceptors)
    .send<String, Never>(
      request,
      (r) => r.statusCode == 200 ? r.success(r.text) : r.undocumented(),
      call: call,
    );

/// Answers the requests in order with [answers]; the last one repeats.
FakeTransport _answers(List<TransportResponse> answers) {
  var next = 0;
  return FakeTransport(
    (_) => answers[next < answers.length - 1 ? next++ : next],
  );
}

TransportResponse _ok([String text = 'ok']) =>
    FakeTransport.response(text, 200, 'text/plain');

TransportResponse _status(int status, [Map<String, List<String>>? headers]) =>
    TransportResponse(
      statusCode: status,
      headers: headers ?? const {},
      body: const Stream.empty(),
    );

void main() {
  test('BearerAuth reads the token when the attempt is sent', () async {
    var token = 'one';
    final transport = _answers([_status(401), _ok()]);
    await _send(transport, [
      RefreshOn401(() async => token = 'two'),
      BearerAuth(() => token),
    ]);
    expect(
      [for (final r in transport.requests) r.headers['authorization']],
      [
        ['Bearer one'],
        ['Bearer two'],
      ],
    );
  });

  test('RefreshOn401 refreshes once for 401s that arrive together', () async {
    final refreshed = Completer<void>();
    var refreshes = 0;
    final transport = GatedTransport(
      (request, index) async => index < 2 ? _status(401) : _ok(),
    );
    final interceptors = [
      RefreshOn401(() {
        refreshes++;
        return refreshed.future;
      }),
    ];
    final calls = [
      _send(transport, interceptors),
      _send(transport, interceptors),
    ];
    await transport.started(1);
    await Future<void>.delayed(Duration.zero);
    refreshed.complete();
    final results = await Future.wait(calls);
    expect(refreshes, 1);
    expect(results, everyElement(isA<Success<String, Never>>()));
  });

  test('RefreshOn401 does not refresh again for a 401 of an older token '
      'that arrives after the refresh', () async {
    var refreshes = 0;
    final late = Completer<void>();
    final transport = GatedTransport((request, index) async {
      if (index == 1) await late.future;
      return index < 2 ? _status(401) : _ok();
    });
    final interceptors = [
      RefreshOn401(() async {
        refreshes++;
      }),
    ];
    final first = _send(transport, interceptors);
    final second = _send(transport, interceptors);
    await transport.started(1);
    expect(await first, isA<Success<String, Never>>());
    late.complete();
    expect(await second, isA<Success<String, Never>>());
    expect(refreshes, 1);
  });

  test('Backoff429 waits Retry-After and sends the call again', () {
    fakeAsync((async) {
      final transport = _answers([
        _status(429, {
          'retry-after': ['2'],
        }),
        _ok(),
      ]);
      Result<String, Never>? result;
      _send(transport, const [Backoff429()]).then((r) => result = r);
      async.elapse(const Duration(seconds: 1));
      expect(transport.requests, hasLength(1));
      async.elapse(const Duration(seconds: 1));
      expect(transport.requests, hasLength(2));
      expect(result, isA<Success<String, Never>>());
    });
  });

  test('Backoff429 steps aside for an event stream', () async {
    final transport = _answers([_status(429), _ok()]);
    await ClientPipeline(
      transport: transport,
      interceptors: const [Backoff429(delay: Duration.zero)],
    ).openEvents<String, Never>(
      const OperationRequest(
        OperationInfo(operationId: 'watch', method: 'GET', pathTemplate: '/w'),
        streamStatuses: {200},
      ),
      (m) => m.data,
      (r) => r.undocumented(),
      reconnection: .off,
    );
    expect(transport.requests, hasLength(1));
  });

  test('Dedupe sends identical GETs in flight once', () async {
    final gate = Completer<void>();
    final transport = GatedTransport((request, index) async {
      await gate.future;
      return _ok('pet');
    });
    final interceptors = [Dedupe()];
    final calls = [
      _send(transport, interceptors),
      _send(transport, interceptors),
    ];
    await transport.started(0);
    await Future<void>.delayed(Duration.zero);
    gate.complete();
    final results = await Future.wait(calls);
    expect(transport.requests, hasLength(1));
    expect(
      [for (final r in results) (r as Success<String, Never>).data],
      [
        'pet',
        'pet',
      ],
    );
  });

  test('Dedupe cancels only the caller whose signal fires', () async {
    final gate = Completer<void>();
    final transport = GatedTransport((request, index) async {
      await gate.future;
      return _ok('pet');
    });
    final interceptors = [Dedupe()];
    final cancel = CancelSignal();
    final leader = _send(
      transport,
      interceptors,
      call: CallOptions(cancel: cancel),
    );
    final follower = _send(transport, interceptors);
    await transport.started(0);
    await Future<void>.delayed(Duration.zero);
    cancel.cancel('disposed');
    expect(await leader, isA<Cancelled<String, Never>>());
    gate.complete();
    expect(await follower, isA<Success<String, Never>>());
    expect(transport.requests, hasLength(1));
  });

  test('CurlLogger logs a curl line and the bodies', () async {
    final lines = <String>[];
    await _send(_answers([_ok('a pet')]), [CurlLogger(lines.add)]);
    expect(lines, [
      "curl -X GET '/pet'",
      '#1 < 200 a pet',
    ]);
  });

  test('CallTimeout fails a slow call with a timeout', () async {
    final transport = GatedTransport(
      (request, index) => Completer<TransportResponse>().future,
    );
    final result = await _send(transport, const [
      CallTimeout(Duration(milliseconds: 20)),
    ]);
    expect(
      result,
      isA<TransportError<String, Never>>().having(
        (e) => e.exception.kind,
        'kind',
        TransportExceptionKind.timeout,
      ),
    );
  });

  test(
    'FaultInjection answers a configured operation without sending',
    () async {
      final transport = _answers([_ok()]);
      final result = await _send(transport, const [
        FaultInjection({'getPet'}),
      ]);
      expect(
        result,
        isA<UndocumentedStatus<String, Never>>().having(
          (e) => e.statusCode,
          'status',
          503,
        ),
      );
      expect(transport.requests, isEmpty);
    },
  );
}
