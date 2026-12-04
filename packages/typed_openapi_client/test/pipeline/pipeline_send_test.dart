import 'package:test/test.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

import '../helpers/fake_transport.dart';

const _info = OperationInfo(
  operationId: 'getPet',
  method: 'GET',
  pathTemplate: '/pets',
);

/// An interceptor that answers every call with [result], never sending.
final class _Fabricate implements Interceptor {
  const _Fabricate(this.result);

  final Result<Object?, Object?> result;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) async =>
      CallOutcome(request: x.request, result: result);
}

Future<Result<int, String>> _send(Interceptor interceptor) =>
    ClientPipeline(
      transport: FakeTransport.json(200, 1),
      interceptors: [interceptor],
    ).send<int, String>(
      const OperationRequest(_info),
      (r) => r.success(r.json! as int),
    );

void main() {
  test('send without interceptors decodes the response', () async {
    final result =
        await ClientPipeline(
          transport: FakeTransport.json(200, 7),
        ).send<int, Never>(
          const OperationRequest(_info),
          (r) => r.success(r.json! as int),
        );
    expect((result as Success<int, Never>).data, 7);
  });

  test('a result an interceptor fabricates for another operation is a '
      'StateError', () {
    expect(
      _send(const _Fabricate(Success<String, Never>('x', statusCode: 200))),
      throwsStateError,
    );
  });

  test('a TransportError of other type arguments is rebuilt', () async {
    const exception = TransportException(.timeout, 'slow');
    final result = await _send(
      const _Fabricate(
        TransportError<Object?, Object?>(exception, StackTrace.empty),
      ),
    );
    expect((result as TransportError<int, String>).exception, exception);
  });

  test('a Cancelled of other type arguments is rebuilt', () async {
    const exception = TransportException(.cancelled, 'stop');
    final result = await _send(
      const _Fabricate(
        Cancelled<Object?, Object?>(exception, StackTrace.empty),
      ),
    );
    expect((result as Cancelled<int, String>).exception, exception);
  });
}
