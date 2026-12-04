import '../transport/transport_request.dart';
import '../transport/transport_response.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'observer_set.dart';

/// How the attempts of one chain send a request and read its response:
/// a call's (`CallHandler`) or an event-stream connection's
/// (`EventHandler`).
abstract interface class AttemptHandler {
  /// Sends [request]; a request that gets no response throws a
  /// `TransportException`.
  Future<TransportResponse> send(TransportRequest request);

  /// The outcome of [response] to [request], shown to [observers]; [clock]
  /// runs since the attempt started and [bytesOut] counts the bytes sent.
  /// The handler tells [observers] when the attempt is done.
  Future<CallOutcome> read(
    CallRequest request,
    TransportResponse response,
    Stopwatch clock,
    int Function() bytesOut,
    ObserverSet observers,
  );
}
