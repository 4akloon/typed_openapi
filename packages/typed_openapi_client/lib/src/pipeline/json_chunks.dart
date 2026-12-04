import 'dart:convert';

import '../client/client_results.dart';
import '../json/json_decode_exception.dart';
import '../request/raw_response.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import 'body_observer.dart';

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

  /// The result of [decode] on the JSON [body] of a response with [head]
  /// to [request]; text that is not JSON is a [DecodeError] without a raw
  /// body.
  Future<Result<T, E>> decode<T, E>(
    Stream<List<int>> body,
    ResponseHead head,
    Result<T, E> Function(RawResponse response) decode,
    RequestMeta request,
  ) async {
    final Object? json;
    try {
      json = await parse(body);
    } on JsonDecodeException catch (e) {
      return _results.decodeError(
        e,
        head.statusCode,
        null,
        head.headers,
        request: request,
      );
    }
    return _results.decode(
      RawResponse(
        statusCode: head.statusCode,
        body: json,
        headers: head.headers,
        request: request,
      ),
      decode,
    );
  }

  static const _results = ClientResults();

  static final Converter<List<int>, Object?> _utf8Json = const Utf8Decoder()
      .fuse(const JsonDecoder());
}
