import 'dart:async';

import 'body_observer.dart';
import 'call_request.dart';

/// A tap: the factory of one attempt's observer and its byte limit.
typedef TapRegistration = ({
  BodyObserver Function(int attempt) open,
  int limit,
});

/// A change applied to the request of every attempt.
typedef RequestChange = FutureOr<CallRequest> Function(CallRequest request);

/// The taps and request changes one link of the chain registered, with the
/// scope of the link above.
///
/// A link registers into its own scope, and the link below gets a fresh
/// child of it on each `next`, so a registration reaches every attempt
/// below its link and is dropped with the child when `next` returns: a
/// retry from above never repeats a registration made below.
final class ExchangeScope {
  /// Creates a scope below [parent], or the root scope.
  ExchangeScope({this.parent});

  /// The scope of the link above, or null for the root.
  final ExchangeScope? parent;

  /// The taps this scope's link registered, in order.
  final List<TapRegistration> taps = [];

  /// The request changes this scope's link registered, in order.
  final List<RequestChange> changes = [];

  /// A fresh scope below this one.
  ExchangeScope child() => ExchangeScope(parent: this);

  /// Every tap from the root down to this scope, outermost first.
  List<TapRegistration> allTaps() => [...?parent?.allTaps(), ...taps];

  /// Every change from the root down to this scope, outermost first.
  List<RequestChange> allChanges() => [...?parent?.allChanges(), ...changes];
}
