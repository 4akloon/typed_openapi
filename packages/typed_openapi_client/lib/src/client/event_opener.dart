import '../pipeline/chain.dart';
import '../pipeline/interceptor.dart';
import '../pipeline/outcome_cast.dart';
import '../pipeline/transport_terminal.dart';
import '../request/operation_request.dart';
import '../request/raw_response.dart';
import '../request/replayable_body.dart';
import '../result/result.dart';
import '../sse/sse_item.dart';
import '../sse/sse_message.dart';
import '../sse/sse_options.dart';
import '../sse/sse_reconnector.dart';
import '../transport/client_transport.dart';
import 'call_options.dart';
import 'event_call.dart';
import 'event_handler.dart';
import 'request_builder.dart';
import 'stream_opening.dart';
import 'traced_result.dart';

/// Opens the event streams of `ClientPipeline.openEvents`: the first
/// connection, the reconnections, and the error responses that are read to
/// the end.
final class EventOpener {
  /// Creates the opener over [transport], building requests with
  /// [builder] and running each connection through [interceptors].
  const EventOpener(this.transport, this.builder, this.interceptors);

  /// The transport every connection goes through.
  final ClientTransport transport;

  /// Builds the request of each connection.
  final RequestBuilder builder;

  /// The interceptors of the client, outermost first.
  final List<Interceptor> interceptors;

  /// Opens [request] as `ClientPipeline.openEvents` describes.
  Future<Result<Stream<SseItem<T>>, E>> open<T, E>(
    OperationRequest request,
    T Function(SseMessage message) decodeEvent,
    Result<Stream<SseItem<T>>, E> Function(RawResponse response) decodeError, {
    required CallOptions? call,
    required SseReconnection reconnection,
  }) async {
    final event = EventCall(request, decodeEvent, decodeError, call);
    final result = await _openReconnecting(event, reconnection);
    return switch (event.tracer) {
      final tracer? => TracedResult(tracer).wrap(result),
      null => result,
    };
  }

  /// The first connection, retried while the call and the operation allow
  /// it, with reconnection around its stream when they ask for it.
  Future<Result<Stream<SseItem<T>>, E>> _openReconnecting<T, E>(
    EventCall<T, E> event,
    SseReconnection reconnection,
  ) async {
    final call = event.call;
    final options = call?.sse ?? const SseOptions();
    final reconnects = reconnection.reconnects(options);
    final isReplayable = ReplayableBody.isReplayable(event.request.body);
    final canRepeat = reconnection != SseReconnection.off && isReplayable;
    final first = await StreamOpening<T, E>(
      event,
      (resume) => _connect(event, resume),
    ).open(retries: canRepeat && (event.settings.retryOpen ?? reconnects));
    if (first case Success(
      :final data,
      :final statusCode,
      :final headers,
    ) when statusCode != 204 && reconnects && isReplayable) {
      return Success(
        SseReconnector<T>(
          event.settings,
          event.plan,
          (resume) => _connect(event, resume),
          cancel: call?.cancel,
          onCancel: event.signals.cancel,
        ).bind(data),
        statusCode: statusCode,
        headers: headers,
      );
    }
    return first;
  }

  /// One connection: it runs the chain from the top, sends
  /// `Last-Event-ID` and starts the decoder from [resume].
  Future<Result<Stream<SseItem<T>>, E>> _connect<T, E>(
    EventCall<T, E> event,
    SseResume resume,
  ) async {
    final signal = event.signals.next();
    event.tracer?.connect(event.nextConnection());
    final request = builder
        .callRequest(
          event.request,
          event.call,
          events: true,
          lastEventId: resume.lastEventId,
        )
        .copyWith(cancel: signal);
    final outcome = await Chain(
      interceptors,
      TransportTerminal(
        EventHandler(transport, event, signal, resume),
        builder,
        onSendProgress: event.call?.onSendProgress,
      ),
    ).run(request);
    return OutcomeCast.resultOf<Stream<SseItem<T>>, E>(outcome);
  }
}
