import 'dart:async';

import 'package:meta/meta.dart';

import '../sse/cancellable_wait.dart';
import 'body_observer.dart';
import 'call_request.dart';
import 'exchange_scope.dart';

/// What one interceptor sees of a call: the request it got, and the
/// registrations that reach every attempt below it.
///
/// A tap or change registered here applies to each attempt made through
/// this interceptor's `next` calls; one made by an interceptor below is
/// dropped when its `next` returns, so a retry from above does not repeat
/// it.
final class Exchange {
  /// Creates the exchange of one link over its own [scope].
  @internal
  Exchange.of(this.request, this._scope);

  /// The request this interceptor got.
  final CallRequest request;

  final ExchangeScope _scope;

  /// Registers a tap: [open] makes the observer of each attempt, which sees
  /// up to [limit] bytes of each body.
  void tap(BodyObserver Function(int attempt) open, {int limit = 65536}) =>
      _scope.taps.add((open: open, limit: limit));

  /// Registers [change], applied to the request of each attempt just before
  /// it is encoded and sent (a fresh token on a retry).
  void onAttempt(FutureOr<CallRequest> Function(CallRequest request) change) =>
      _scope.changes.add(change);

  /// Waits [delay]; completes at once when the request's cancel fires.
  Future<void> wait(Duration delay) async {
    final cancel = request.cancel;
    if (cancel?.isCancelled ?? false) return;
    final waiting = CancellableWait(null);
    unawaited(cancel?.whenCancelled.then((_) => waiting.cancel()));
    await waiting.wait(delay);
  }
}
