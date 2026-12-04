import 'dart:typed_data';

import '../json/json_decode_exception.dart';
import '../pipeline/attempt_handler.dart';
import '../pipeline/body_observer.dart';
import '../pipeline/call_outcome.dart';
import '../pipeline/call_request.dart';
import '../pipeline/observer_set.dart';
import '../request/raw_response.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import '../sse/idle_timeout.dart';
import '../sse/sse_item.dart';
import '../sse/sse_item_decoder.dart';
import '../sse/sse_reconnector.dart';
import '../transport/cancel_signal.dart';
import '../transport/client_transport.dart';
import '../transport/transport_exception.dart';
import '../transport/transport_request.dart';
import '../transport/transport_response.dart';
import 'client_results.dart';
import 'event_call.dart';
import 'handshake.dart';
import 'progress_counter.dart';
import 'response_reader.dart';

/// The attempts of one event-stream connection: sent under the call's
/// handshake timeout, a stream status read as items, any other status read
/// to the end and decoded with the error decoder.
final class EventHandler<T, E> implements AttemptHandler {
  /// Creates the handler of the connection of [_event] over [_transport]
  /// that [_signal] closes and that resumes from [_resume].
  const EventHandler(this._transport, this._event, this._signal, this._resume);

  final ClientTransport _transport;
  final EventCall<T, E> _event;
  final CancelSignal _signal;
  final SseResume _resume;

  static const _results = ClientResults();

  @override
  Future<TransportResponse> send(TransportRequest request) => Handshake(
    _event.settings.handshakeTimeout,
  ).send(_transport, request, _signal);

  @override
  Future<CallOutcome> read(
    CallRequest request,
    TransportResponse response,
    Stopwatch clock,
    int Function() bytesOut,
    ObserverSet observers,
  ) async {
    _event.tracer?.open(response.statusCode);
    observers.head(ResponseHead(response.statusCode, response.headers));
    CallOutcome outcome(Result<Object?, Object?> result, int bytesIn) =>
        CallOutcome(
          request: request,
          result: result,
          statusCode: response.statusCode,
          headers: response.headers,
          bytesIn: bytesIn,
          bytesOut: bytesOut(),
          elapsed: clock.elapsed,
        );
    if (!_event.request.streamStatuses.contains(response.statusCode)) {
      final (result, bytesIn) = await _failed(
        response,
        request.meta,
        observers,
      );
      return observers.end(outcome(result, bytesIn));
    }
    CallOutcome? opened;
    final items = _items(response, observers, () {
      if (opened case final done?) observers.done(done);
    });
    return opened = outcome(
      Success<Stream<SseItem<T>>, E>(
        items,
        statusCode: response.statusCode,
        headers: response.headers,
      ),
      0,
    );
  }

  /// The items decoded from the body of [response]; [observers] see each
  /// event, and [onClose] runs when the stream ends.
  Stream<SseItem<T>> _items(
    TransportResponse response,
    ObserverSet observers,
    void Function() onClose,
  ) {
    final watched = switch (_event.settings.idleTimeout) {
      final timeout? => IdleTimeout(
        timeout,
        onIdle: () => _signal.cancel('the event stream was idle'),
      ).bind(response.body),
      null => response.body,
    };
    final heard = watched.map((chunk) {
      _event.signals.heard();
      return chunk;
    });
    final body = ProgressCounter(
      _event.call?.onReceiveProgress,
    ).count(heard, ResponseReader.totalOf(response));
    final tracer = _event.tracer;
    return SseItemDecoder<T>(
      _event.decodeEvent,
      onClose: () {
        _signal.cancel('the event stream was closed');
        onClose();
      },
      onMessage: tracer == null && observers.isEmpty
          ? null
          : (message) {
              tracer?.event(message.event, message.id);
              observers.event(message);
            },
      onComment: tracer?.heartbeat,
      lastEventId: _resume.lastEventId,
      retry: _resume.retry,
      maxEventLength: _event.settings.maxEventLength,
    ).bind(body);
  }

  /// Reads the whole body of a response that did not open the stream,
  /// parses it (JSON by content type) and decodes it with the error
  /// decoder; with the count of bytes read.
  Future<(Result<Stream<SseItem<T>>, E>, int)> _failed(
    TransportResponse response,
    RequestMeta request,
    ObserverSet observers,
  ) async {
    final Uint8List bytes;
    try {
      bytes = await ResponseReader(_event.call?.onReceiveProgress).readAll(
        TransportResponse(
          statusCode: response.statusCode,
          headers: response.headers,
          body: observers.response(response.body),
        ),
      );
    } on TransportException catch (e, stackTrace) {
      return (_results.failure<Stream<SseItem<T>>, E>(e, stackTrace), 0);
    } on Exception catch (e, stackTrace) {
      // The transport's own exception while reading the body breaks its
      // contract; it is still a transport failure. An Error reaches the
      // caller.
      return (_results.unexpected<Stream<SseItem<T>>, E>(e, stackTrace), 0);
    }
    return (_decode(response, bytes, request), bytes.length);
  }

  Result<Stream<SseItem<T>>, E> _decode(
    TransportResponse response,
    Uint8List bytes,
    RequestMeta request,
  ) {
    final Object? body;
    try {
      body = RawResponse.parse(bytes, response.headers);
    } on JsonDecodeException catch (e) {
      return _results.decodeError(
        e,
        response.statusCode,
        bytes,
        response.headers,
        request: request,
      );
    }
    return _results.decode(
      RawResponse(
        statusCode: response.statusCode,
        body: body,
        headers: response.headers,
        request: request,
      ),
      _event.decodeError,
    );
  }
}
