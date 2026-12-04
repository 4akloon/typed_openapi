import 'package:meta/meta.dart';

import '../result/result.dart';
import 'call_request.dart';

/// What a call came to, as each interceptor gets it back from the next
/// link: the request that was sent last, the response's head, the bytes
/// counted, and the [Result] the operation's decoder gave.
@immutable
final class CallOutcome {
  /// Creates an outcome.
  const CallOutcome({
    required this.request,
    required this.result,
    this.statusCode,
    this.headers = const {},
    this.bytesIn = 0,
    this.bytesOut = 0,
    this.elapsed = Duration.zero,
  });

  /// The request of the attempt that produced this outcome.
  final CallRequest request;

  /// The response status, or null when no response arrived.
  final int? statusCode;

  /// The response headers, lower-case; empty when no response arrived.
  final Map<String, List<String>> headers;

  /// The response body bytes read.
  final int bytesIn;

  /// The request body bytes sent.
  final int bytesOut;

  /// The time from the start of the attempt to the [result].
  final Duration elapsed;

  /// The decoded result, or the failure.
  final Result<Object?, Object?> result;
}
