import 'dart:typed_data';

import '../client/client_results.dart';
import '../client/response_reader.dart';
import '../json/json_decode_exception.dart';
import '../request/operation_request.dart';
import '../request/raw_response.dart';
import '../result/result.dart';
import '../transport/transport_exception.dart';
import '../transport/transport_response.dart';
import 'call_context.dart';
import 'json_chunks.dart';
import 'off_isolate_decoder.dart';

/// Reads one response body and decodes it, parsing a JSON success as it
/// arrives: on the calling isolate when the body is known to be small, on
/// another one otherwise.
final class ResponseDecoding {
  /// Creates the decoding of responses whose JSON is parsed on the calling
  /// isolate below [inlineDecodeLimit] bytes and by [offIsolate] above.
  const ResponseDecoding({
    required this.inlineDecodeLimit,
    required this.offIsolate,
  });

  /// The `Content-Length` below which a JSON body is parsed inline.
  final int inlineDecodeLimit;

  /// Parses the JSON bodies that are not parsed inline.
  final OffIsolateDecoder offIsolate;

  static const _results = ClientResults();

  /// Reads [body], the body of [response], and decodes it with the
  /// decoder of [context].
  ///
  /// Text, bytes, an error status and a body whose headers are not JSON
  /// are read whole, as a [DecodeError] keeps their text; a JSON success
  /// is parsed as it arrives and its [DecodeError] has no raw body.
  Future<Result<T, E>> decode<T, E>(
    TransportResponse response,
    Stream<List<int>> body,
    CallContext<T, E> context,
  ) async {
    Uint8List? whole;
    final RawResponse raw;
    try {
      if (_isStreamed(response, context.responseKind)) {
        raw = RawResponse(
          statusCode: response.statusCode,
          body: await _parse(response, body),
          headers: response.headers,
        );
      } else {
        whole = await _readAll(body);
        raw = ResponseReader.raw(response, whole, context.responseKind);
      }
    } on JsonDecodeException catch (e) {
      final status = response.statusCode;
      return _results.decodeError(e, status, whole, response.headers);
    } on TransportException catch (e, stackTrace) {
      return _results.failure(e, stackTrace);
    } on Exception catch (e, stackTrace) {
      return _results.unexpected(e, stackTrace);
    }
    return _results.decode(raw, context.decode);
  }

  static bool _isStreamed(TransportResponse response, ResponseKind kind) =>
      kind == .json &&
      response.statusCode < 400 &&
      RawResponse.isJson(response.headers);

  Future<Object?> _parse(TransportResponse response, Stream<List<int>> body) {
    final length = ResponseReader.totalOf(response);
    return length >= 0 && length < inlineDecodeLimit
        ? const JsonChunks().parse(body)
        : offIsolate.decode(body);
  }

  static Future<Uint8List> _readAll(Stream<List<int>> body) async {
    final bytes = BytesBuilder(copy: false);
    await body.forEach(bytes.add);
    return bytes.takeBytes();
  }
}
