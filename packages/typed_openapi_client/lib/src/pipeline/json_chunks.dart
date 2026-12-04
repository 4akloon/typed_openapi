import 'dart:convert';

import '../json/json_decode_exception.dart';

/// Parses a JSON body as its chunks arrive, so the text of the body is
/// never held whole.
final class JsonChunks {
  /// Creates the parser.
  const JsonChunks();

  /// The value of the UTF-8 JSON text [body]: null for an empty body.
  ///
  /// Text that is not JSON, or not UTF-8, throws [JsonDecodeException].
  Future<Object?> parse(Stream<List<int>> body) async {
    Object? value;
    var isEmpty = true;
    final sink = _utf8Json.startChunkedConversion(
      ChunkedConversionSink<Object?>.withCallback(
        (values) => value = values.single,
      ),
    );
    try {
      await for (final chunk in body) {
        if (chunk.isEmpty) continue;
        isEmpty = false;
        sink.add(chunk);
      }
      if (isEmpty) return null;
      sink.close();
    } on FormatException {
      throw JsonDecodeException(
        expected: 'a JSON body',
        actual: 'text that is not JSON',
      );
    }
    return value;
  }

  static final Converter<List<int>, Object?> _utf8Json = const Utf8Decoder()
      .fuse(const JsonDecoder());
}
