import 'dart:typed_data';

import '../request/raw_response.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import 'body_observer.dart';
import 'json_chunks.dart';

/// Decodes a large JSON body on the web, where there are no isolates: on
/// the calling thread, still as the chunks arrive.
///
/// dart2js's chunked JSON sink keeps the text and parses it at the end, so
/// the bytes are never held whole but the string is.
final class OffIsolateDecoder {
  /// Creates the decoder.
  const OffIsolateDecoder();

  /// The result of [decode] on the JSON [body] of the response with [head]
  /// to [request].
  Future<Result<T, E>> decode<T, E>(
    Stream<Uint8List> body,
    ResponseHead head,
    Result<T, E> Function(RawResponse response) decode,
    RequestMeta request,
  ) => const JsonChunks().decode(body, head, decode, request);
}
