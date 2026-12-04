import 'body_observer.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'exchange_scope.dart';

/// The last link of the chain: it sends a request through the transport,
/// or answers it with a given response, and decodes the result.
abstract interface class Terminal {
  /// Sends [request] as one attempt, with the taps and changes of [scope].
  Future<CallOutcome> attempt(CallRequest request, ExchangeScope scope);

  /// Decodes [body] with [head] as the answer to [request] without sending
  /// it, as one attempt with the taps of [scope] (`Next.respond`).
  Future<CallOutcome> respond(
    CallRequest request,
    ExchangeScope scope,
    ResponseHead head,
    Stream<List<int>> body,
  );
}
