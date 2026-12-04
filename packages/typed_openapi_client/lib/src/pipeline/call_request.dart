import 'package:meta/meta.dart';

import '../request/operation_info.dart';
import '../request/replayable_body.dart';
import '../request/request_meta.dart';
import '../transport/cancel_signal.dart';

/// One call as an interceptor sees it: what will be sent, before its body
/// is encoded.
///
/// Immutable: an interceptor changes a request by passing a changed copy
/// ([withHeader], [copyWith]) to the next link.
@immutable
final class CallRequest {
  /// Creates a request.
  const CallRequest({
    required this.operation,
    required this.method,
    required this.target,
    this.headers = const {},
    this.body,
    this.contentType,
    this.isEventStream = false,
    this.cancel,
    this.extra = const {},
  });

  /// The operation of the call.
  final OperationInfo operation;

  /// The HTTP method.
  final String method;

  /// The path with its encoded query, resolved against the transport's base
  /// URL.
  final String target;

  /// The headers in the order they are sent; never `Content-Type` or
  /// `Content-Length`, which the body's encoding sets.
  final Map<String, List<String>> headers;

  /// The body before it is encoded: a [JsonBody], a form, multipart or file
  /// body, text, bytes, or null for none.
  final Object? body;

  /// The media type of [body].
  final String? contentType;

  /// Whether the call opens an event stream.
  final bool isEventStream;

  /// The signal that cancels the call.
  final CancelSignal? cancel;

  /// Values for the transport, as `CallOptions.extra` gave them.
  final Map<String, Object?> extra;

  /// Whether [body] can be sent again, so the call can be retried.
  bool get isReplayable => ReplayableBody.isReplayable(body);

  /// A copy whose header [name] (in any case) is [value], in the place of
  /// the first spelling of the name; a [value] of null removes it, and a
  /// new header goes last.
  CallRequest withHeader(String name, String? value) {
    final lower = name.toLowerCase();
    final key = headers.keys
        .where((key) => key.toLowerCase() == lower)
        .firstOrNull;
    return copyWith(
      headers: {
        for (final MapEntry(key: header, value: values) in headers.entries)
          if (header.toLowerCase() != lower)
            header: values
          else if (header == key && value != null)
            header: [value],
        if (key == null && value != null) name: [value],
      },
    );
  }

  /// The operation, method and target of this request, as failures carry
  /// them.
  RequestMeta get meta =>
      RequestMeta(operation: operation, method: method, target: target);

  /// A copy with the fields given; [clearBody] and [clearCancel] set
  /// [body] and [cancel] to null.
  CallRequest copyWith({
    String? target,
    Map<String, List<String>>? headers,
    Object? body,
    String? contentType,
    CancelSignal? cancel,
    Map<String, Object?>? extra,
    bool clearBody = false,
    bool clearCancel = false,
  }) => CallRequest(
    operation: operation,
    method: method,
    target: target ?? this.target,
    headers: headers ?? this.headers,
    body: clearBody ? null : body ?? this.body,
    contentType: contentType ?? this.contentType,
    isEventStream: isEventStream,
    cancel: clearCancel ? null : cancel ?? this.cancel,
    extra: extra ?? this.extra,
  );
}
