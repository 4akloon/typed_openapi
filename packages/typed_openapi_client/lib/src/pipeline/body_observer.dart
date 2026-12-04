import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../sse/sse_message.dart';
import 'call_outcome.dart';

/// Sees the bytes of one attempt of a call, as an interceptor's tap opened
/// it (`Exchange.tap`).
///
/// Every method is synchronous, so an observer cannot hold the socket
/// back; a chunk is an unmodifiable view of the bytes sent or received,
/// not a copy. The tap's limit holds for each body: past it the observer
/// gets [truncated] and no more bytes of that body. What a method throws
/// goes to the zone, never into the call; an `Exception` also detaches the
/// observer for the rest of the attempt.
abstract interface class BodyObserver {
  /// A chunk of the request body, before the transport sends it.
  void requestChunk(Uint8List chunk);

  /// The status and headers of the response.
  void responseHead(ResponseHead head);

  /// A chunk of the response body, before the decoder reads it.
  void responseChunk(Uint8List chunk);

  /// An event of an event stream, in place of its bytes.
  void event(SseMessage message);

  /// The tap's limit was reached for the body being read; no more bytes of
  /// it come.
  void truncated();

  /// The attempt ended with [outcome].
  void done(CallOutcome outcome);
}

/// The status and headers of a response, as a [BodyObserver] sees them.
@immutable
final class ResponseHead {
  /// Creates the head of a response.
  const ResponseHead(this.statusCode, this.headers);

  /// The HTTP status code.
  final int statusCode;

  /// The headers, names in lower case.
  final Map<String, List<String>> headers;
}
