import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Sends a call again after a 429 Too Many Requests, waiting the
/// `Retry-After` seconds, else a delay that doubles from [delay]. Event
/// streams retry their own way (`SseOptions`), so it steps aside for them.
final class Backoff429 implements Interceptor {
  /// Creates the interceptor.
  const Backoff429({
    this.maxRetries = 3,
    this.delay = const Duration(seconds: 1),
  });

  /// How many times a call is sent again.
  final int maxRetries;

  /// The first wait when the response has no `Retry-After`.
  final Duration delay;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) async {
    final request = x.request;
    if (request.isEventStream || !request.isReplayable) return next(request);
    var outcome = await next(request);
    var backoff = delay;
    for (var retry = 0; retry < maxRetries; retry++) {
      if (outcome.statusCode != 429) break;
      // x.wait ends early when the call is cancelled; the next attempt then
      // comes back as Cancelled.
      await x.wait(_retryAfter(outcome) ?? backoff);
      backoff *= 2;
      outcome = await next(request);
    }
    return outcome;
  }

  /// The delta-seconds of `Retry-After`, or null.
  static Duration? _retryAfter(CallOutcome outcome) {
    final value = outcome.headers['retry-after']?.firstOrNull;
    final seconds = value == null ? null : int.tryParse(value.trim());
    return seconds == null || seconds < 0 ? null : Duration(seconds: seconds);
  }
}
