import 'package:meta/meta.dart';

/// Wakes the open event streams that have it in `SseOptions.wake`: after
/// the app comes back from the background, or when the network changes.
///
/// One object may serve every stream of a client (a default in
/// `CallOptions.sse`). A stream listens to it only while it is open and
/// reconnecting, so a wake that lives as long as the client holds no
/// listener of a stream that ended. A stream that does not reconnect
/// ignores it.
final class SseWake {
  /// Creates a wake with no stream listening.
  SseWake();

  final Set<void Function(Duration? dropIfSilentFor)> _streams = {};

  /// Cuts a backoff or cooldown wait short and starts the count of failed
  /// attempts again; a connection that received no chunk for at least
  /// [dropIfSilentFor] (a dead socket after a sleep) is dropped and opened
  /// again at once. None of it counts as a failure.
  void wakeUp({Duration? dropIfSilentFor}) {
    for (final stream in [..._streams]) {
      stream(dropIfSilentFor);
    }
  }

  /// Drops the current connection of every stream and reconnects at once,
  /// with `Last-Event-ID`; not counted as a failure. A stream that waits
  /// for an attempt stops waiting.
  void reconnectNow() => wakeUp(dropIfSilentFor: Duration.zero);

  /// How many streams listen, for tests.
  @visibleForTesting
  int get openStreams => _streams.length;

  /// Adds [stream] to the streams a wake reaches; the returned function
  /// removes it.
  @internal
  void Function() listen(void Function(Duration? dropIfSilentFor) stream) {
    _streams.add(stream);
    return () => _streams.remove(stream);
  }
}
