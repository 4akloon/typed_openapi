import '../client/client_results.dart';
import '../client/request_builder.dart';
import '../result/result.dart';
import '../transport/transport_exception.dart';
import '../transport/transport_response.dart';
import 'attempt_handler.dart';
import 'body_observer.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'exchange_scope.dart';
import 'observer_set.dart';
import 'terminal.dart';

/// The last link of a chain: each arrival is one attempt, which applies
/// the registered changes, encodes the body afresh, sends it and reads the
/// response as its [AttemptHandler] says.
final class TransportTerminal implements Terminal {
  /// Creates the terminal of one call or connection, whose requests
  /// [_builder] encodes and [_handler] sends and reads; [onSendProgress]
  /// counts the bytes of each attempt.
  TransportTerminal(this._handler, this._builder, {this.onSendProgress});

  final AttemptHandler _handler;
  final RequestBuilder _builder;

  /// Called with the bytes sent and the body's length, per attempt.
  final void Function(int count, int total)? onSendProgress;

  int _attempts = 0;

  static const _results = ClientResults();

  @override
  Future<CallOutcome> attempt(CallRequest request, ExchangeScope scope) async {
    final clock = Stopwatch()..start();
    if (_attempts++ > 0 && !request.isReplayable) {
      throw StateError(
        'The request body can be sent once (a FileUpload.stream), so an '
        'interceptor cannot send ${request.operation.operationId} again.',
      );
    }
    var current = request;
    for (final change in scope.allChanges()) {
      current = await change(current);
    }
    final observers = ObserverSet.open(scope.allTaps(), _attempts);
    var bytesOut = 0;
    final sent = _builder.transportRequest(
      current,
      _builder.encoder.encodeBody(current.body, current.contentType),
      onSendProgress: (count, total) {
        bytesOut = count;
        onSendProgress?.call(count, total);
      },
      observe: observers.request,
    );
    if (current.cancel case final cancel? when cancel.isCancelled) {
      final result = _results.cancelledBefore<Object?, Object?>(cancel);
      return observers.end(_failed(current, clock, result));
    }
    final TransportResponse response;
    try {
      response = await _handler.send(sent);
    } on TransportException catch (e, stackTrace) {
      final result = _results.failure<Object?, Object?>(e, stackTrace);
      return observers.end(_failed(current, clock, result));
    }
    return _handler.read(current, response, clock, () => bytesOut, observers);
  }

  @override
  Future<CallOutcome> respond(
    CallRequest request,
    ExchangeScope scope,
    ResponseHead head,
    Stream<List<int>> body,
  ) {
    _attempts++;
    final response = TransportResponse(
      statusCode: head.statusCode,
      headers: head.headers,
      body: body,
    );
    final observers = ObserverSet.open(scope.allTaps(), _attempts);
    final clock = Stopwatch()..start();
    return _handler.read(request, response, clock, () => 0, observers);
  }

  static CallOutcome _failed(
    CallRequest request,
    Stopwatch clock,
    Result<Object?, Object?> result,
  ) => CallOutcome(request: request, result: result, elapsed: clock.elapsed);
}
