import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../sse/sse_message.dart';
import 'body_observer.dart';
import 'call_outcome.dart';
import 'exchange_scope.dart';

/// The observers of one attempt, opened from the taps the chain
/// registered, each held to its tap's limit.
///
/// Every delivery runs guarded in the current zone: what an observer
/// throws goes to the zone, never into the bytes of the call, and an
/// `Exception` also detaches that observer for the rest of the attempt.
final class ObserverSet {
  const ObserverSet._(this._taps);

  /// Opens the observer of each of [taps] for attempt [attempt] (from 1);
  /// with no taps, the empty set, which delivers nothing.
  factory ObserverSet.open(List<TapRegistration> taps, int attempt) {
    if (taps.isEmpty) return empty;
    opened++;
    return ObserverSet._([
      for (final tap in taps) _OpenTap(tap.open(attempt), tap.limit),
    ]);
  }

  /// The set with no observers.
  static const empty = ObserverSet._([]);

  /// How many non-empty sets were opened, for tests.
  @visibleForTesting
  static int opened = 0;

  final List<_OpenTap> _taps;

  /// Whether the set has no observers.
  bool get isEmpty => _taps.isEmpty;

  /// [body] with every chunk shown to the observers as a request chunk.
  Stream<List<int>> request(Stream<List<int>> body) =>
      _tee(body, (tap, chunk) => tap.request(chunk));

  /// Shows the status and headers of the response.
  void head(ResponseHead head) =>
      _each((tap) => tap.observer.responseHead(head));

  /// [body] with every chunk shown to the observers as a response chunk.
  Stream<List<int>> response(Stream<List<int>> body) =>
      _tee(body, (tap, chunk) => tap.response(chunk));

  /// Shows an event of an event stream; the length of its data counts
  /// against the limit of the response body.
  void event(SseMessage message) => _each((tap) => tap.event(message));

  /// Tells the observers the attempt ended with [outcome].
  void done(CallOutcome outcome) => _each((tap) => tap.observer.done(outcome));

  /// Tells the observers the attempt ended with [outcome], and returns it.
  CallOutcome end(CallOutcome outcome) {
    done(outcome);
    return outcome;
  }

  Stream<List<int>> _tee(
    Stream<List<int>> body,
    void Function(_OpenTap tap, Uint8List chunk) deliver,
  ) => isEmpty
      ? body
      : body.map((chunk) {
          // The transport contract allows any List<int>; a view needs bytes.
          final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
          _each((tap) => deliver(tap, bytes));
          return bytes;
        });

  void _each(void Function(_OpenTap tap) deliver) {
    for (final tap in _taps) {
      if (tap.isDetached) continue;
      // runGuarded hands an Error to the zone too, out of the byte path,
      // so a failing observer never fails the call.
      Zone.current.runGuarded(() {
        try {
          deliver(tap);
        } on Exception {
          tap.isDetached = true;
          rethrow;
        }
      });
    }
  }
}

/// One opened observer and what it has seen of each body.
final class _OpenTap {
  _OpenTap(this.observer, this.limit);

  final BodyObserver observer;
  final int limit;
  bool isDetached = false;
  final _request = _Budget();
  final _response = _Budget();

  void request(Uint8List chunk) =>
      _request.pass(chunk, limit, observer.requestChunk, observer.truncated);

  void response(Uint8List chunk) =>
      _response.pass(chunk, limit, observer.responseChunk, observer.truncated);

  void event(SseMessage message) {
    if (_response.admits(message.data.length, limit, observer.truncated)) {
      observer.event(message);
    }
  }
}

/// The bytes of one body an observer has seen against its limit.
final class _Budget {
  int _seen = 0;
  bool _isTruncated = false;

  void pass(
    Uint8List chunk,
    int limit,
    void Function(Uint8List chunk) see,
    void Function() truncated,
  ) {
    if (_isTruncated) return;
    final room = limit - _seen;
    if (chunk.length <= room) {
      _seen += chunk.length;
      see(chunk.asUnmodifiableView());
      return;
    }
    _isTruncated = true;
    if (room > 0) {
      see(Uint8List.sublistView(chunk, 0, room).asUnmodifiableView());
    }
    _seen = limit;
    truncated();
  }

  /// Whether [size] more units fit; the first that does not makes the
  /// observer [truncated], and nothing is admitted after it.
  bool admits(int size, int limit, void Function() truncated) {
    if (_isTruncated) return false;
    if (size <= limit - _seen) {
      _seen += size;
      return true;
    }
    _isTruncated = true;
    _seen = limit;
    truncated();
    return false;
  }
}
