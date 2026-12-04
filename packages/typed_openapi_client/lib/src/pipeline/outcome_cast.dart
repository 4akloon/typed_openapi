import '../result/result.dart';
import 'call_outcome.dart';

/// Gives back the operation's types of the result a chain returned.
final class OutcomeCast {
  const OutcomeCast._();

  /// The result of [outcome] as a `Result<T, E>`: a [TransportError] or
  /// [Cancelled] made with other type arguments (by an interceptor or the
  /// chain's guard) is rebuilt with these; any other result of another
  /// type is a [StateError], since an interceptor returned the result of
  /// another operation.
  static Result<T, E> resultOf<T, E>(CallOutcome outcome) =>
      switch (outcome.result) {
        final Result<T, E> result => result,
        TransportError(:final exception, :final stackTrace) => TransportError(
          exception,
          stackTrace,
        ),
        Cancelled(:final exception, :final stackTrace) => Cancelled(
          exception,
          stackTrace,
        ),
        final other => throw StateError(
          'An interceptor returned ${other.runtimeType}, which is not a '
          'result of this operation (Result<$T, $E>).',
        ),
      };
}
