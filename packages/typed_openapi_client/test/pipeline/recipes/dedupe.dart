import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Sends identical GETs that run at the same time once: the calls that
/// arrive while the first is in flight get its outcome, and so its
/// `Result`. Identical means the same target and headers.
///
/// The shared request runs without a cancel signal, so one caller's cancel
/// (a disposed widget) returns `Cancelled` to that caller only, and the
/// others still get the response. The shared request runs to its end even
/// when every caller cancelled.
final class Dedupe implements Interceptor {
  final Map<String, Future<CallOutcome>> _inFlight = {};

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    final request = x.request;
    if (request.method != 'GET' || request.isEventStream) return next(request);
    final key = '${request.target} ${request.headers}';
    // A block body: `remove` returns this future, and whenComplete would
    // wait for it, which is itself.
    final shared = _inFlight[key] ??=
        next(
          request.copyWith(clearCancel: true),
        ).whenComplete(() {
          _inFlight.remove(key);
        });
    final cancel = request.cancel;
    if (cancel == null) return shared;
    return Future.any([
      shared,
      cancel.whenCancelled.then((_) => _cancelled(x)),
    ]);
  }

  static CallOutcome _cancelled(Exchange x) => CallOutcome(
    request: x.request,
    result: Cancelled<Object?, Object?>(
      TransportException(
        .cancelled,
        'The call was cancelled.',
        cause: x.request.cancel?.reason,
      ),
      StackTrace.current,
    ),
  );
}
