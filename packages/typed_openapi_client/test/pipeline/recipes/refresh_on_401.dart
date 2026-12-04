import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Refreshes the credentials once when a call gets 401 and sends it again.
/// Calls that get 401 while a refresh runs wait for that refresh instead of
/// starting their own. Put it outside the interceptor that adds the token
/// (`BearerAuth`), so the second attempt reads the new one.
final class RefreshOn401 implements Interceptor {
  /// Creates the interceptor; [refresh] gets new credentials.
  RefreshOn401(this.refresh);

  /// Gets new credentials.
  final Future<void> Function() refresh;

  Future<void>? _refreshing;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) async {
    final outcome = await next(x.request);
    // A body that can be sent once (a file stream) cannot be sent again.
    if (outcome.statusCode != 401 || !x.request.isReplayable) return outcome;
    await (_refreshing ??= refresh().whenComplete(() => _refreshing = null));
    return next(x.request);
  }
}
