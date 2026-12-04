import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Answers the calls of the operations in [operationIds] with [status]
/// without sending them, to try the app's error paths. The operation's
/// decoder reads the answer as it reads a real one.
final class FaultInjection implements Interceptor {
  /// Creates the interceptor.
  const FaultInjection(this.operationIds, {this.status = 503});

  /// The `operationId`s that fail.
  final Set<String> operationIds;

  /// The status they get.
  final int status;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) =>
      operationIds.contains(x.request.operation.operationId)
      ? next.respond(status)
      : next(x.request);
}
