import '../client/progress_counter.dart';
import '../client/response_reader.dart';
import '../transport/client_transport.dart';
import '../transport/transport_request.dart';
import '../transport/transport_response.dart';
import 'attempt_handler.dart';
import 'body_observer.dart';
import 'call_context.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'observer_set.dart';
import 'response_decoding.dart';

/// The attempts of a call: sent through the transport, the response read
/// to the end and decoded as the call's [ResponseDecoding] says.
final class CallHandler<T, E> implements AttemptHandler {
  /// Creates the handler of the call of [_context] over [_transport].
  const CallHandler(this._transport, this._context);

  final ClientTransport _transport;
  final CallContext<T, E> _context;

  @override
  Future<TransportResponse> send(TransportRequest request) =>
      _transport.send(request);

  @override
  Future<CallOutcome> read(
    CallRequest request,
    TransportResponse response,
    Stopwatch clock,
    int Function() bytesOut,
    ObserverSet observers,
  ) async {
    observers.head(ResponseHead(response.statusCode, response.headers));
    var bytesIn = 0;
    final body = ProgressCounter(_context.options.onReceiveProgress)
        .count(
          observers.response(response.body),
          ResponseReader.totalOf(response),
        )
        .map((chunk) {
          bytesIn += chunk.length;
          return chunk;
        });
    final result = await _context.decoding.decode(
      response,
      body,
      _context,
      request.meta,
    );
    return observers.end(
      CallOutcome(
        request: request,
        result: result,
        statusCode: response.statusCode,
        headers: response.headers,
        bytesIn: bytesIn,
        bytesOut: bytesOut(),
        elapsed: clock.elapsed,
      ),
    );
  }
}
