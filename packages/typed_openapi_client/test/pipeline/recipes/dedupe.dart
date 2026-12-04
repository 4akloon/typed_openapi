import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Sends identical GETs that run at the same time once: the calls that
/// arrive while the first is in flight get its outcome, and so its
/// `Result`. Identical means the same target and headers. A cancel of the
/// first call cancels them all.
final class Dedupe implements Interceptor {
  final Map<String, Future<CallOutcome>> _inFlight = {};

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    final request = x.request;
    if (request.method != 'GET' || request.isEventStream) return next(request);
    final key = '${request.target} ${request.headers}';
    // A block body: `remove` returns this future, and whenComplete would
    // wait for it, which is itself.
    return _inFlight[key] ??= next(request).whenComplete(() {
      _inFlight.remove(key);
    });
  }
}
