import 'dart:async';

import 'package:typed_openapi_client/src/pipeline/exchange_scope.dart';
import 'package:typed_openapi_client/src/pipeline/terminal.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

/// A [Terminal] that records each request and the request changes its
/// scope held, and answers a success with status 200.
final class RecordingTerminal implements Terminal {
  /// The requests that reached the terminal, in order.
  final List<CallRequest> requests = [];

  /// The changes each arrival's scope held, outermost first.
  final List<List<FutureOr<CallRequest> Function(CallRequest request)>>
  changes = [];

  @override
  Future<CallOutcome> attempt(CallRequest request, ExchangeScope scope) async {
    requests.add(request);
    changes.add(scope.allChanges());
    return CallOutcome(
      request: request,
      statusCode: 200,
      result: const Success<Object?, Object?>(null, statusCode: 200),
    );
  }

  @override
  Future<CallOutcome> respond(
    CallRequest request,
    ExchangeScope scope,
    ResponseHead head,
    Stream<List<int>> body,
  ) async => CallOutcome(
    request: request,
    statusCode: head.statusCode,
    result: Success<Object?, Object?>(null, statusCode: head.statusCode),
  );
}
