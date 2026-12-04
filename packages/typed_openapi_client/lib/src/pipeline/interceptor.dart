import 'call_outcome.dart';
import 'exchange.dart';
import 'next.dart';

/// A link of the request pipeline: it sees each call on its way to the
/// transport and its outcome on the way back.
///
/// It passes the request on with `next(request)` (changed or not), may
/// call `next` again to retry, may answer without the transport with
/// `next.respond`, and returns the outcome. An `Exception` it throws
/// becomes a failure outcome for the link above.
abstract interface class Interceptor {
  /// Handles the call of [x]; [next] is the rest of the chain.
  Future<CallOutcome> intercept(Exchange x, Next next);
}
