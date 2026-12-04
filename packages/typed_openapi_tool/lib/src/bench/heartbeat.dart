import 'dart:async';

/// Measures how long the main isolate is kept from running other events: a
/// timer that should fire every millisecond records each late tick.
///
/// This counts everything the event loop does for a decode (parsing, the
/// copy of a message received from another isolate), which a stopwatch
/// around the code of one isolate cannot see.
final class Heartbeat {
  /// Creates a heartbeat that is not running.
  Heartbeat();

  static const _period = Duration(milliseconds: 1);

  final Stopwatch _clock = Stopwatch();
  Timer? _timer;
  Duration _last = Duration.zero;
  Duration _busy = Duration.zero;
  Duration _longest = Duration.zero;

  /// Starts ticking.
  void start() {
    _clock.start();
    _timer = Timer.periodic(_period, (_) => _tick());
  }

  /// Stops ticking and returns the time the loop was held beyond the
  /// period, in total and for the longest single stall.
  ({Duration busy, Duration longest}) stop() {
    _tick();
    _timer?.cancel();
    return (busy: _busy, longest: _longest);
  }

  void _tick() {
    final now = _clock.elapsed;
    final gap = now - _last;
    _last = now;
    if (gap <= _period) return;
    final held = gap - _period;
    _busy += held;
    if (held > _longest) _longest = held;
  }
}
