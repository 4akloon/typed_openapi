import 'call_outcome.dart';
import 'call_request.dart';
import 'exchange.dart';
import 'exchange_scope.dart';
import 'interceptor.dart';
import 'next.dart';
import 'terminal.dart';

/// Runs a call through [interceptors] in order, outermost first, and then
/// [terminal].
final class Chain {
  /// Creates the chain of [interceptors] ending in [terminal].
  const Chain(this.interceptors, this.terminal);

  /// The links, outermost first.
  final List<Interceptor> interceptors;

  /// The last link.
  final Terminal terminal;

  /// Runs [request] through the whole chain.
  Future<CallOutcome> run(CallRequest request) =>
      Next.link(this, 0, ExchangeScope(), request).call(request);

  /// Runs [request] from the link at [index], below the link whose scope is
  /// [scope]: the link gets a fresh child of it, the terminal [scope]
  /// itself.
  Future<CallOutcome> from(
    int index,
    CallRequest request,
    ExchangeScope scope,
  ) {
    if (index == interceptors.length) return terminal.attempt(request, scope);
    final child = scope.child();
    return interceptors[index].intercept(
      Exchange.of(request, child),
      Next.link(this, index + 1, child, request),
    );
  }
}
