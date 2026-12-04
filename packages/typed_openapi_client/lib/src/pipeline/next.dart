import 'package:meta/meta.dart';

import '../client/client_results.dart';
import '../transport/transport_exception.dart';
import 'body_observer.dart';
import 'call_outcome.dart';
import 'call_request.dart';
import 'chain.dart';
import 'exchange_scope.dart';

/// The rest of the chain below an interceptor.
///
/// `next(request)` passes a request on and completes with its outcome; it
/// never throws an `Exception`: one thrown below (by an interceptor or the
/// transport) is a failure outcome, a `TransportException` keeping its
/// kind. An `Error` is not caught.
final class Next {
  /// Creates the rest of [chain] from the link at [index], below the link
  /// whose scope is [scope] and whose request is [request].
  @internal
  const Next.link(this._chain, this._index, this._scope, this._request);

  final Chain _chain;
  final int _index;
  final ExchangeScope _scope;
  final CallRequest _request;

  /// Passes [request] to the next link and returns its outcome.
  Future<CallOutcome> call(CallRequest request) =>
      _guard(request, () => _chain.from(_index, request, _scope));

  /// Answers the call without the transport: the operation's decoder reads
  /// [body] with [statusCode] and [headers], as one attempt that the taps
  /// see.
  Future<CallOutcome> respond(
    int statusCode, {
    Map<String, List<String>> headers = const {},
    Stream<List<int>> body = const Stream.empty(),
  }) => _guard(
    _request,
    () => _chain.terminal.respond(
      _request,
      _scope,
      ResponseHead(statusCode, headers),
      body,
    ),
  );

  static Future<CallOutcome> _guard(
    CallRequest request,
    Future<CallOutcome> Function() run,
  ) async {
    const results = ClientResults();
    try {
      return await run();
    } on TransportException catch (e, stackTrace) {
      return CallOutcome(
        request: request,
        result: results.failure(e, stackTrace),
      );
    } on Exception catch (e, stackTrace) {
      return CallOutcome(
        request: request,
        result: results.unexpected(e, stackTrace),
      );
    }
  }
}
