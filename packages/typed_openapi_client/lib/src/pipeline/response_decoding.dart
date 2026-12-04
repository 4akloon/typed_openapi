import 'dart:typed_data';

import '../client/client_results.dart';
import '../client/response_reader.dart';
import '../json/json_decode_exception.dart';
import '../request/operation_request.dart';
import '../request/raw_response.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import '../transport/transport_exception.dart';
import '../transport/transport_response.dart';
import 'body_observer.dart';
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

  /// Reads [body], the body of [response] to [request], and decodes it
  /// with the decoder of [context].
  ///
  /// Text, bytes, an error status and a body whose headers are not JSON
  /// are read whole, as a [DecodeError] keeps their text; a JSON success
  /// is parsed as it arrives and its [DecodeError] has no raw body.
  Future<Result<T, E>> decode<T, E>(
    TransportResponse response,
    Stream<List<int>> body,
    CallContext<T, E> context,
    RequestMeta request,
  ) async {
    try {
      return await _decode(response, body, context, request);
    } on TransportException catch (e, stackTrace) {
      return _results.failure(e, stackTrace);
    } on Exception catch (e, stackTrace) {
      return _results.unexpected(e, stackTrace);
    }
  }

  Future<Result<T, E>> _decode<T, E>(
    TransportResponse response,
    Stream<List<int>> body,
    CallContext<T, E> context,
    RequestMeta request,
  ) async {
    if (!_isStreamed(response, context.responseKind)) {
      return _whole(response, await _readAll(body), context, request);
    }
    final head = ResponseHead(response.statusCode, response.headers);
    final length = _isEncoded(response) ? -1 : ResponseReader.totalOf(response);
    if (length >= 0 && length < inlineDecodeLimit) {
      return const JsonChunks().decode(body, head, context.decode, request);
    }
    return offIsolate.decode(_bytes(body), head, context.decode, request);
  }

  /// Whether the body has a content coding: `dart:io` keeps the compressed
  /// `Content-Length` while it hands out the decoded bytes, so the length
  /// is no measure of the text to parse.
  static bool _isEncoded(TransportResponse response) =>
      response.headers['content-encoding']?.any(
        (value) => value.trim().toLowerCase() != 'identity',
      ) ??
      false;

  static Result<T, E> _whole<T, E>(
    TransportResponse response,
    Uint8List bytes,
    CallContext<T, E> context,
    RequestMeta request,
  ) {
    final RawResponse raw;
    try {
      raw = ResponseReader.raw(
        response,
        bytes,
        context.responseKind,
        request: request,
      );
    } on JsonDecodeException catch (e) {
      return _results.decodeError(
        e,
        response.statusCode,
        bytes,
        response.headers,
        request: request,
      );
    }
    return _results.decode(raw, context.decode);
  }

  static bool _isStreamed(TransportResponse response, ResponseKind kind) =>
      kind == .json &&
      response.statusCode < 400 &&
      RawResponse.isJson(response.headers);

  // The transport contract allows any List<int>; a transfer needs bytes.
  static Stream<Uint8List> _bytes(Stream<List<int>> body) => body.map(
    (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
  );

  static Future<Uint8List> _readAll(Stream<List<int>> body) async {
    final bytes = BytesBuilder(copy: false);
    await body.forEach(bytes.add);
    return bytes.takeBytes();
  }
}
