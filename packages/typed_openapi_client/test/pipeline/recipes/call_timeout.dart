import 'dart:async';

import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Fails a call that takes longer than [timeout], every retry below it
/// included, with a `TransportError` of kind timeout. For an event stream
/// it bounds the opening only.
final class CallTimeout implements Interceptor {
  /// Creates the interceptor.
  const CallTimeout(this.timeout);

  /// The longest a call may take.
  final Duration timeout;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) async {
    final signal = CancelSignal();
    // The call's own cancel still works: it cancels the linked signal.
    final outer = x.request.cancel;
    unawaited(outer?.whenCancelled.then((_) => signal.cancel(outer.reason)));
    var timedOut = false;
    final timer = Timer(timeout, () {
      timedOut = true;
      signal.cancel('timeout');
    });
    try {
      final outcome = await next(x.request.copyWith(cancel: signal));
      if (!timedOut || outcome.result is! Cancelled) return outcome;
      return CallOutcome(
        request: outcome.request,
        result: TransportError<Object?, Object?>(
          TransportException(.timeout, 'The call took longer than $timeout.'),
          StackTrace.current,
        ),
        elapsed: outcome.elapsed,
      );
    } finally {
      timer.cancel();
    }
  }
}
