import 'dart:convert';
import 'dart:typed_data';

import 'package:typed_openapi_client/typed_openapi_client.dart';

/// A [BodyObserver] that records what it sees, in order.
final class RecordingObserver implements BodyObserver {
  /// Every call, as a short line: `request 5`, `head 200`, `done`.
  final List<String> log = [];

  /// The request chunks, as the observer got them.
  final List<Uint8List> requestChunks = [];

  /// The response chunks, as the observer got them.
  final List<Uint8List> responseChunks = [];

  /// The request bytes seen, as text.
  String get requestText => utf8.decode([...requestChunks.expand((c) => c)]);

  /// The response bytes seen, as text.
  String get responseText => utf8.decode([...responseChunks.expand((c) => c)]);

  @override
  void requestChunk(Uint8List chunk) {
    requestChunks.add(chunk);
    log.add('request ${chunk.length}');
  }

  @override
  void responseHead(ResponseHead head) => log.add('head ${head.statusCode}');

  @override
  void responseChunk(Uint8List chunk) {
    responseChunks.add(chunk);
    log.add('response ${chunk.length}');
  }

  @override
  void event(SseMessage message) => log.add('event ${message.event}');

  @override
  void truncated() => log.add('truncated');

  @override
  void done(CallOutcome outcome) => log.add('done');
}
