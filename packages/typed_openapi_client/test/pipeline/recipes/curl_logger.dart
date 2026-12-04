import 'dart:convert';
import 'dart:typed_data';

import 'package:typed_openapi_client/typed_openapi_client.dart';

/// Logs each call as a curl line and, per attempt, the status and the first
/// [limit] bytes of each body. Put it innermost to log every retry; the
/// headers that `onAttempt` changes add (a token) are not in the line.
final class CurlLogger implements Interceptor {
  /// Creates the logger, which writes to [log].
  const CurlLogger(this.log, {this.limit = 2048});

  /// Where the lines go.
  final void Function(String line) log;

  /// The bytes of each body that are logged.
  final int limit;

  @override
  Future<CallOutcome> intercept(Exchange x, Next next) {
    log(curl(x.request));
    x.tap((attempt) => _BodyLog(log, attempt), limit: limit);
    return next(x.request);
  }

  /// The curl command of [request]; its target is relative to the base URL.
  static String curl(CallRequest request) => [
    'curl -X ${request.method}',
    for (final MapEntry(:key, :value) in request.headers.entries)
      for (final item in value) "-H '$key: $item'",
    "'${request.target}'",
  ].join(' ');
}

/// What one attempt sent and received, logged when it ends.
final class _BodyLog implements BodyObserver {
  _BodyLog(this._log, this._attempt);

  final void Function(String line) _log;
  final int _attempt;
  final BytesBuilder _sent = BytesBuilder(copy: false);
  final BytesBuilder _received = BytesBuilder(copy: false);
  int? _status;
  bool _isTruncated = false;

  @override
  void requestChunk(Uint8List chunk) => _sent.add(chunk);

  @override
  void responseHead(ResponseHead head) => _status = head.statusCode;

  @override
  void responseChunk(Uint8List chunk) => _received.add(chunk);

  @override
  void event(SseMessage message) =>
      _log('#$_attempt event ${message.event}: ${message.data}');

  @override
  void truncated() => _isTruncated = true;

  @override
  void done(CallOutcome outcome) {
    final more = _isTruncated ? ' ...' : '';
    if (_sent.isNotEmpty) _log('#$_attempt > ${_text(_sent)}$more');
    _log('#$_attempt < ${_status ?? 'no response'} ${_text(_received)}$more');
  }

  static String _text(BytesBuilder bytes) =>
      utf8.decode(bytes.takeBytes(), allowMalformed: true);
}
