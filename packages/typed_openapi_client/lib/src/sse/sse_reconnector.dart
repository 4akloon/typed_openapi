import 'dart:async';

import '../client/connection_signals.dart';
import '../result/result.dart';
import '../transport/transport_exception.dart';
import 'cancellable_wait.dart';
import 'reconnection_plan.dart';
import 'sse_item.dart';
import 'sse_settings.dart';

/// Where a new connection of an event stream picks up: the last event id
/// (sent as `Last-Event-ID`) and the server's last reconnection time.
typedef SseResume = ({String lastEventId, Duration? retry});

/// Keeps an event stream going across connections (R12.5).
///
/// When a connection ends ([SseDisconnected] from the server closing it or
/// from a failed connection), the stream emits [SseReconnecting], waits,
/// and calls [reopen] with the last event id. A new connection's items
/// follow; a failed attempt that [SseSettings.shouldRetry] accepts is the
/// next attempt, and a `Retry-After` of its response lengthens the wait.
/// The stream ends with [SseDisconnected] when [SseSettings.maxAttempts]
/// attempts in a row bring no message (never, when it is null), when the
/// request is cancelled (the listener cancels, or the call's signal in
/// [signals] is cancelled, also during a wait), when an attempt fails in a way that
/// [SseSettings.shouldRetry] refuses (the `Failure` is the cause), or with
/// 204 No Content, which tells a client to stop reconnecting. While open it
/// listens to `SseSettings.wake`: a wake cuts a wait short and resets the
/// count, and may drop a silent connection, which then reconnects at once
/// without counting as a failure.
final class SseReconnector<T>
    extends StreamTransformerBase<SseItem<T>, SseItem<T>> {
  /// Creates the reconnection of one call.
  const SseReconnector(this.settings, this.plan, this.reopen, this.signals);

  /// The call's settings: the classifier, the clock of the waits.
  final SseSettings settings;

  /// The delays and the number of attempts, shared with the opening.
  final ReconnectionPlan plan;

  /// Opens the stream again from a [SseResume].
  final Future<Result<Stream<SseItem<T>>, Object?>> Function(SseResume resume)
  reopen;

  /// The call's connections: its cancel signal, the current connection's
  /// signal (cancelled with the listener, which aborts a request [reopen]
  /// has in flight) and its silence.
  final ConnectionSignals signals;

  @override
  Stream<SseItem<T>> bind(Stream<SseItem<T>> stream) =>
      _Reconnection<T>(this).start(stream);
}

/// The state of one reconnecting stream.
final class _Reconnection<T> {
  _Reconnection(this._owner)
    : _sleep = CancellableWait(_owner.settings.wait),
      _plan = _owner.plan;

  final SseReconnector<T> _owner;
  final CancellableWait _sleep;
  final ReconnectionPlan _plan;
  // Set in start, before anything can listen.
  late final StreamController<SseItem<T>> _out;
  StreamSubscription<SseItem<T>>? _current;
  String _lastEventId = '';
  Duration? _retry;
  bool _closed = false;
  TransportException? _cancel;
  // Read once: every wait races the same future, and a signal is asked for
  // it once per call, not once per reconnection.
  Future<void>? _cancelled;
  void Function()? _unlisten;
  // Completed by a wake: the wait in progress ends.
  Completer<void>? _woken;

  Stream<SseItem<T>> start(Stream<SseItem<T>> first) {
    final outer = _owner.signals.outer;
    _cancelled = outer?.whenCancelled;
    _cancelled?.then((_) {
      _cancel = TransportException(
        .cancelled,
        'The call was cancelled.',
        cause: outer?.reason,
        stackTrace: StackTrace.current,
      );
      _sleep.cancel();
    });
    _out = StreamController<SseItem<T>>(
      onListen: () {
        _unlisten = _owner.settings.wake?.listen(_onWake);
        _listen(first);
      },
      onPause: () => _current?.pause(),
      onResume: () => _current?.resume(),
      onCancel: () {
        _closed = true;
        _unlisten?.call();
        _sleep.cancel();
        _owner.signals.cancel();
        return _current?.cancel();
      },
    );
    return _out.stream;
  }

  void _listen(Stream<SseItem<T>> stream) {
    // An Error of the event decoder: a bug, forwarded as M7 does.
    _current = stream.listen(_onItem, onError: _fail);
    // The listener may have paused during a wait or a reopen, when there
    // was no connection to pause.
    if (_out.isPaused) _current?.pause();
  }

  /// Ends the stream with [error], which user code threw: the one error a
  /// stream gives.
  void _fail(Object error, StackTrace stackTrace) {
    if (_closed) return;
    _closed = true;
    _unlisten?.call();
    _out
      ..addError(error, stackTrace)
      ..close();
  }

  void _onItem(SseItem<T> item) {
    switch (item) {
      case SseEvent(:final id, :final retry):
        _remember(id, retry);
        _out.add(item);
      case SseDecodeError(:final message):
        _remember(message.id, message.retry);
        _out.add(item);
      case SseReconnecting() || SseReconnected():
        _out.add(item);
      case SseDisconnected(cause: TransportException(kind: .cancelled)):
        _end(item);
      case SseDisconnected(:final cause, :final stackTrace):
        // A dropped event (SseEventIgnored) still moves the id and counts as
        // progress: the connection worked.
        _lastEventId = item.lastEventId;
        if (item.retry case final retry?) _retry = retry;
        if (item.receivedMessage) _plan.reset();
        _current = null;
        unawaited(_reconnect(cause, stackTrace));
    }
  }

  void _remember(String id, Duration? retry) {
    _lastEventId = id;
    _retry = retry;
    _plan.reset();
  }

  Future<void> _reconnect(
    Object? cause,
    StackTrace? stackTrace, [
    Failure<Object?, Object?>? failure,
  ]) async {
    try {
      await _nextConnection(cause, stackTrace, failure);
    } on Object catch (error, trace) {
      // Not awaited by anyone: an escaping error would hang the stream and
      // reach the zone. It comes from user code (a `wait` or an interceptor)
      // or from the transport, and is a bug as an Error in a decoder is.
      _fail(error, trace);
    }
  }

  /// Waits and opens the next connection after the end of one for [cause];
  /// [failure] is the answer of a failed attempt, whose `Retry-After`
  /// counts.
  Future<void> _nextConnection(
    Object? cause,
    StackTrace? stackTrace,
    Failure<Object?, Object?>? failure,
  ) async {
    final step = _plan.next(_retry, failure: failure);
    if (step == null) return _end(_disconnected(cause, stackTrace));
    final (:attempt, :delay) = step;
    _out.add(
      SseReconnecting(attempt, delay, cause: cause, stackTrace: stackTrace),
    );
    try {
      await _wait(delay);
    } on Exception catch (e, trace) {
      // An injected `wait` that fails ends the stream, as in the opening.
      return _end(_disconnected(e, trace));
    }
    if (_closed) return;
    if (_cancel case final cancel?) {
      return _end(_disconnected(cancel, cancel.stackTrace));
    }
    final result = await _owner.reopen((
      lastEventId: _lastEventId,
      retry: _retry,
    ));
    _resume(result, attempt);
  }

  /// Goes on with the [result] of the attempt [attempt].
  void _resume(Result<Stream<SseItem<T>>, Object?> result, int attempt) {
    final isNoContent = switch (result) {
      Success(statusCode: 204) => true,
      _ => false,
    };
    if (_closed || isNoContent) {
      // Listening and cancelling closes the connection of the response.
      if (result case Success(:final data)) data.listen(null).cancel();
      _end(_disconnected(null, null));
      return;
    }
    switch (result) {
      case Success(:final data):
        _out.add(SseReconnected(attempt));
        _listen(data);
      case Cancelled(:final exception, :final stackTrace):
        _end(_disconnected(exception, stackTrace));
      case final Failure<Stream<SseItem<T>>, Object?> failure:
        final (cause, stackTrace) = switch (failure) {
          TransportError(:final exception, :final stackTrace) => (
            exception,
            stackTrace,
          ),
          _ => (failure, null),
        };
        if (_owner.settings.shouldRetry(failure)) {
          unawaited(_reconnect(cause, stackTrace, failure));
        } else {
          _end(_disconnected(cause, stackTrace));
        }
    }
  }

  Future<void> _wait(Duration delay) async {
    final woken = _woken = Completer<void>();
    try {
      await Future.any([_sleep.wait(delay), woken.future, ?_cancelled]);
    } finally {
      _woken = null;
    }
  }

  /// A wake: the count starts again, a wait in progress ends, and a
  /// connection silent for at least [dropIfSilentFor] is dropped.
  void _onWake(Duration? dropIfSilentFor) {
    if (_closed) return;
    _plan.reset();
    if (_woken case final woken? when !woken.isCompleted) {
      _sleep.cancel();
      return woken.complete();
    }
    final current = _current;
    if (current == null || dropIfSilentFor == null) return;
    if (_owner.signals.silence < dropIfSilentFor) return;
    _current = null;
    // Cancelling the items closes the connection; it ends no stream.
    unawaited(current.cancel());
    unawaited(_reconnectAfterWake());
  }

  /// Opens the next connection at once after a wake dropped one: attempt 1,
  /// not counted by the plan.
  Future<void> _reconnectAfterWake() async {
    _out.add(const SseReconnecting(1, Duration.zero));
    try {
      final result = await _owner.reopen((
        lastEventId: _lastEventId,
        retry: _retry,
      ));
      _resume(result, 1);
    } on Object catch (error, trace) {
      // As in _reconnect: nobody awaits this.
      _fail(error, trace);
    }
  }

  /// The last item of the stream: it carries the last event id and retry
  /// the stream saw.
  SseDisconnected<T> _disconnected(Object? cause, StackTrace? stackTrace) =>
      SseDisconnected(
        cause: cause,
        stackTrace: stackTrace,
        lastEventId: _lastEventId,
        retry: _retry,
      );

  void _end(SseDisconnected<T> last) {
    if (_closed) return;
    _closed = true;
    _unlisten?.call();
    _out
      ..add(last)
      ..close();
  }
}
