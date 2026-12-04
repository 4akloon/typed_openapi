/// An [Error] a response decoder threw in the isolate that decoded a large
/// body, thrown again on the calling isolate.
///
/// An `Error` is a bug in the decoder (generated code or a converter), so
/// it reaches the caller as one would on the calling isolate; only its
/// text and stack trace cross the isolate boundary.
final class DecodeWorkerError extends Error {
  /// Creates the error of the decoder of [operationId], whose error read
  /// [message] at [remoteStackTrace].
  DecodeWorkerError(this.operationId, this.message, this.remoteStackTrace);

  /// The operation whose response was decoded.
  final String operationId;

  /// The text of the error the decoder threw.
  final String message;

  /// The stack trace of that error in the decoding isolate.
  final String remoteStackTrace;

  @override
  String toString() =>
      'DecodeWorkerError: the decoder of $operationId failed in its '
      'isolate: $message\n$remoteStackTrace';
}
