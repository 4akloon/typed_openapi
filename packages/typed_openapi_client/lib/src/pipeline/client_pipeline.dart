import 'dart:math';

import '../client/call_options.dart';
import '../client/event_opener.dart';
import '../client/request_builder.dart';
import '../json/json_decode_exception.dart';
import '../request/body_encoder.dart';
import '../request/operation_request.dart';
import '../request/raw_response.dart';
import '../result/result.dart';
import '../sse/sse_item.dart';
import '../sse/sse_message.dart';
import '../sse/sse_options.dart';
import '../transport/client_transport.dart';
import '../transport/transport_exception.dart';
import 'call_context.dart';
import 'call_handler.dart';
import 'chain.dart';
import 'interceptor.dart';
import 'off_isolate_decoder.dart';
import 'outcome_cast.dart';
import 'response_decoding.dart';
import 'transport_terminal.dart';

/// Sends an [OperationRequest] through [interceptors] and then a
/// [ClientTransport], and turns every outcome into a [Result]: what every
/// generated group holds.
///
/// - The core builds the request: the path and the query string (one
///   finished target, resolved by the transport against its base URL), the
///   headers and, on every attempt, the body bytes. The transport is used
///   as it is; a request is sent again only when an interceptor calls
///   `next` again.
/// - A response of any status is read to the end and decoded here: the
///   decoder switches on the status, so a transport whose interceptors turn
///   an error into another response still gets a typed result.
/// - A cancel is [Cancelled], another [TransportException] or an
///   `Exception` thrown by an interceptor is [TransportError], a body the
///   decoder rejects with [JsonDecodeException] is [DecodeError], and so is
///   a [FormatException] it throws (a user converter or `Date.parse`
///   rejecting the data), at the root pointer, and a JSON body that does
///   not parse. An [Error] thrown by the decoder, an interceptor or the
///   transport reaches the caller.
final class ClientPipeline {
  /// Sends requests through [interceptors], outermost first, and then
  /// [transport]; [defaults] are merged under the options of every call
  /// ([CallOptions.merge]); [boundary] makes the boundary of each
  /// multipart body (random by default, fixed in tests).
  ClientPipeline({
    required this.transport,
    this.interceptors = const [],
    this.defaults = const CallOptions(),
    this.inlineDecodeLimit = defaultInlineDecodeLimit,
    String Function()? boundary,
  }) : _builder = RequestBuilder(
         BodyEncoder(boundary ?? _randomBoundary),
         defaultHeaders: defaults.headers,
       ),
       _options = defaults.withoutHeaders(),
       _decoding = ResponseDecoding(
         inlineDecodeLimit: inlineDecodeLimit,
         offIsolate: const OffIsolateDecoder(),
       );

  /// The default of [inlineDecodeLimit]: 232 KiB, where decoding on the
  /// main isolate starts to hold it longer than handing the body to
  /// another isolate (measured by the decode benchmark of the tool
  /// package).
  static const int defaultInlineDecodeLimit = 237568;

  /// The transport every request goes through.
  final ClientTransport transport;

  /// The interceptors every call runs through, outermost first.
  final List<Interceptor> interceptors;

  /// The options every call starts from; a call's own options win field by
  /// field.
  final CallOptions defaults;

  /// The size in bytes below which a JSON response is decoded on the
  /// calling isolate.
  final int inlineDecodeLimit;

  final RequestBuilder _builder;

  final ResponseDecoding _decoding;

  // The defaults but their headers, which the builder layers under the
  // operation's; merging a call into this keeps the call's headers alone.
  final CallOptions _options;

  /// Sends [request] and decodes the response of any status with [decode].
  Future<Result<T, E>> send<T, E>(
    OperationRequest request,
    Result<T, E> Function(RawResponse response) decode, {
    CallOptions? call,
  }) async {
    final merged = _options.merge(call);
    final context = CallContext<T, E>(
      decoding: _decoding,
      decode: decode,
      responseKind: request.responseKind,
      options: merged,
    );
    final outcome = await Chain(
      interceptors,
      TransportTerminal(
        CallHandler(transport, context),
        _builder,
        onSendProgress: merged.onSendProgress,
      ),
    ).run(_builder.callRequest(request, merged));
    return OutcomeCast.resultOf<T, E>(outcome);
  }

  /// Opens a `text/event-stream` operation. A status in
  /// [OperationRequest.streamStatuses] gives a [Success] whose stream reads
  /// every event with [decodeEvent]; any other status reads the whole body
  /// and decodes it with [decodeError] (which returns a documented error or
  /// an undocumented status).
  ///
  /// The stream of a [Success] holds the connection open: listen to it, or
  /// the connection stays open. Cancelling the subscription closes the
  /// connection, as does cancelling `call.cancel` (the stream then ends with
  /// [SseDisconnected]). The stream never emits errors, with one exception:
  /// an [Error] thrown by [decodeEvent] is a bug of the program, so it
  /// reaches the listener as a stream error and the stream closes. Problems
  /// with the data are items ([SseDecodeError]), never errors.
  ///
  /// Every connection, the first and each reconnection, runs through the
  /// [interceptors] as a call does (`CallRequest.isEventStream` is true);
  /// a tap sees its events, not its bytes.
  ///
  /// The stream reconnects (R12.5) when [reconnection] and `call.sse` say
  /// so (see [SseReconnection], [SseOptions] and `SseReconnector`); a 204
  /// No Content never reconnects.
  ///
  /// A transient failure of the opening is retried in the same cases, with
  /// the same delays, `Retry-After` and traces ([SseOptions.retryOpen]). The
  /// returned [Future] waits meanwhile: it completes when the stream opens,
  /// when a failure is final, when the attempts are used up (the last
  /// [Failure]) or with [Cancelled] when `call.cancel` fires, also during a
  /// wait. There is no listener to cancel before it completes, so cancel
  /// through `call.cancel`. [SseReconnection.off] and a request body that
  /// can be read once (`FileUpload.stream`) are never sent twice, whatever
  /// `retryOpen` says.
  ///
  /// [OperationRequest.streamStatuses] must not be empty (checked by an
  /// `assert`): a generated method always sets it.
  Future<Result<Stream<SseItem<T>>, E>> openEvents<T, E>(
    OperationRequest request,
    T Function(SseMessage message) decodeEvent,
    Result<Stream<SseItem<T>>, E> Function(RawResponse response) decodeError, {
    CallOptions? call,
    SseReconnection reconnection = .onRequest,
  }) async {
    assert(
      request.streamStatuses.isNotEmpty,
      'openEvents needs OperationRequest.streamStatuses (the documented '
      'success statuses of the event stream): without them every status is '
      'read to the end as an error body, so an endless stream would fill '
      'memory. This is a bug of the generated code.',
    );
    return EventOpener(transport, _builder, interceptors).open(
      request,
      decodeEvent,
      decodeError,
      call: _options.merge(call),
      reconnection: reconnection,
    );
  }

  /// A boundary of 10 random digits after a fixed prefix, as Dio made one.
  static String _randomBoundary() =>
      '--typed-openapi-boundary-'
      '${_random.nextInt(_boundaryRange).toString().padLeft(10, '0')}';

  // 2^32 as a literal: `1 << 32` is 0 when compiled to JavaScript, whose
  // shifts work on 32 bits.
  static const _boundaryRange = 4294967296;

  static final Random _random = Random();
}
