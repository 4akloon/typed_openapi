import 'dart:async';

import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Adds `Authorization: Bearer <token>` to every attempt. The token is read
/// when the attempt is sent, not when the call starts, so a retry after a
/// refresh carries the new one.
final class BearerAuth implements Interceptor {
  /// Creates the interceptor; [token] gives the current token, or null to
  /// send none.
  const BearerAuth(this.token);

  /// The current token.
  final FutureOr<String?> Function() token;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    x.onAttempt(
      (request) async => switch (await token()) {
        final token? => request.withHeader('authorization', 'Bearer $token'),
        null => request,
      },
    );
    return next(x.request);
  }
}
