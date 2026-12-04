import 'package:meta/meta.dart';

import 'operation_info.dart';

/// The request a failure answers: its operation, method and target.
///
/// The [target] is the real path and query as sent, ids and query values
/// included. Whether it reaches a log or a crash reporter is the app's
/// choice: the client never sends it anywhere.
@immutable
final class RequestMeta {
  /// Creates the description of a request.
  const RequestMeta({
    required this.operation,
    required this.method,
    required this.target,
  });

  /// The operation of the request.
  final OperationInfo operation;

  /// The HTTP method.
  final String method;

  /// The path with its encoded query, as sent.
  final String target;
}
