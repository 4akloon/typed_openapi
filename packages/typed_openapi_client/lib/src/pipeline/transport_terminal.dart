import 'dart:typed_data';

import '../client/client_results.dart';
import '../client/response_reader.dart';
import '../json/json_decode_exception.dart';
import '../request/raw_response.dart';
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

  /// Reads [response] to the end as the call's response kind says, shows
  /// it to [observers], and decodes it.
  Future<CallOutcome> _read(
    CallRequest request,
    TransportResponse response,
    Stopwatch clock,
    int Function() bytesOut,
    ObserverSet observers,
  ) async {
    CallOutcome outcome(Result<T, E> result, {int bytesIn = 0}) => _done(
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
    observers.head(ResponseHead(response.statusCode, response.headers));
    final Uint8List bytes;
    try {
      bytes = await ResponseReader(_context.options.onReceiveProgress).readAll(
        TransportResponse(
          statusCode: response.statusCode,
          headers: response.headers,
          body: observers.response(response.body),
        ),
      );
    } on TransportException catch (e, stackTrace) {
      return outcome(_results.failure(e, stackTrace));
    } on Exception catch (e, stackTrace) {
      return outcome(_results.unexpected(e, stackTrace));
    }
    return outcome(_decode(response, bytes), bytesIn: bytes.length);
  }

  Result<T, E> _decode(TransportResponse response, Uint8List bytes) {
    final RawResponse raw;
    try {
      raw = ResponseReader.raw(response, bytes, _context.responseKind);
    } on JsonDecodeException catch (e) {
      return _results.decodeError(
        e,
        response.statusCode,
        bytes,
        response.headers,
      );
    }
    return _results.decode(raw, _context.decode);
  }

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
