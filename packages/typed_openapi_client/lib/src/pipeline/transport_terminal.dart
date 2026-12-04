import '../client/client_results.dart';
import '../client/progress_counter.dart';
import '../client/response_reader.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import '../transport/client_transport.dart';
import '../transport/transport_exception.dart';
import '../transport/transport_response.dart';
import 'body_observer.dart';
import 'call_context.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'exchange_scope.dart';
import 'observer_set.dart';
import 'terminal.dart';

/// The last link of a call's chain: each arrival is one attempt, which
/// applies the registered changes, encodes the body afresh, sends it
/// through the transport and decodes the response.
final class TransportTerminal<T, E> implements Terminal {
  /// Creates the terminal of the call of [_context] over [_transport].
  TransportTerminal(this._transport, this._context);

  final ClientTransport _transport;
  final CallContext<T, E> _context;

  static const _results = ClientResults();

  @override
  Future<CallOutcome> attempt(CallRequest request, ExchangeScope scope) async {
    final clock = Stopwatch()..start();
    if (_context.attempts++ > 0 && !request.isReplayable) {
      throw StateError(
        'The request body can be sent once (a FileUpload.stream), so an '
        'interceptor cannot send ${request.operation.operationId} again.',
      );
    }
    var current = request;
    for (final change in scope.allChanges()) {
      current = await change(current);
    }
    final observers = ObserverSet.open(scope.allTaps(), _context.attempts);
    var bytesOut = 0;
    final onSendProgress = _context.options.onSendProgress;
    final sent = _context.builder.transportRequest(
      current,
      _context.builder.encoder.encodeBody(current.body, current.contentType),
      onSendProgress: (count, total) {
        bytesOut = count;
        onSendProgress?.call(count, total);
      },
      observe: observers.request,
    );
    if (current.cancel case final cancel? when cancel.isCancelled) {
      final result = _results.cancelledBefore<T, E>(cancel);
      return _done(observers, _failed(current, clock, result));
    }
    final TransportResponse response;
    try {
      response = await _transport.send(sent);
    } on TransportException catch (e, stackTrace) {
      final result = _results.failure<T, E>(e, stackTrace);
      return _done(observers, _failed(current, clock, result));
    }
    return _read(current, response, clock, () => bytesOut, observers);
  }

  @override
  Future<CallOutcome> respond(
    CallRequest request,
    ExchangeScope scope,
    ResponseHead head,
    Stream<List<int>> body,
  ) {
    _context.attempts++;
    final response = TransportResponse(
      statusCode: head.statusCode,
      headers: head.headers,
      body: body,
    );
    final observers = ObserverSet.open(scope.allTaps(), _context.attempts);
    return _read(request, response, Stopwatch()..start(), () => 0, observers);
  }

  /// Reads [response] to the end, shows it to [observers], and decodes it
  /// as the call's [ResponseDecoding] says.
  Future<CallOutcome> _read(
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
      _metaOf(request),
    );
    return _done(
      observers,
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

  static RequestMeta _metaOf(CallRequest request) => RequestMeta(
    operation: request.operation,
    method: request.method,
    target: request.target,
  );

  static CallOutcome _done(ObserverSet observers, CallOutcome outcome) {
    observers.done(outcome);
    return outcome;
  }

  static CallOutcome _failed(
    CallRequest request,
    Stopwatch clock,
    Result<Object?, Object?> result,
  ) => CallOutcome(request: request, result: result, elapsed: clock.elapsed);
}
