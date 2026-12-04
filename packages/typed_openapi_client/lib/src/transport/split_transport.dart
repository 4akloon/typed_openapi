import 'client_transport.dart';
import 'transport_request.dart';
import 'transport_response.dart';

/// A transport that sends each request through one of two transports, by a
/// test of the request: what `ClientTransport.split` returns.
final class SplitTransport implements ClientTransport {
  /// Creates the transport: a request that passes [test] goes to [onTrue],
  /// any other to [onFalse].
  const SplitTransport(this.test, this.onTrue, this.onFalse);

  /// Whether a request goes to [onTrue].
  final bool Function(TransportRequest request) test;

  /// The transport of the requests that pass [test].
  final ClientTransport onTrue;

  /// The transport of the other requests.
  final ClientTransport onFalse;

  @override
  Future<TransportResponse> send(TransportRequest request) =>
      (test(request) ? onTrue : onFalse).send(request);
}
