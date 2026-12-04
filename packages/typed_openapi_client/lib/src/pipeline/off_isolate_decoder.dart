import 'json_chunks.dart';

/// Parses a JSON body too large to parse on the calling isolate.
final class OffIsolateDecoder {
  /// Creates the decoder.
  const OffIsolateDecoder();

  /// The value of the UTF-8 JSON text [body]: null for an empty body.
  ///
  /// Text that is not JSON, or not UTF-8, throws `JsonDecodeException`.
  Future<Object?> decode(Stream<List<int>> body) =>
      const JsonChunks().parse(body);
}
