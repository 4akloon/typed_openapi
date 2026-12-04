import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../request/raw_response.dart';
import '../request/request_meta.dart';
import '../result/result.dart';
import 'body_observer.dart';
import 'decode_worker_error.dart';
import 'json_chunks.dart';

/// Decodes a large JSON body in an isolate of its own, so parsing it never
/// holds the calling isolate for long.
///
/// Each call spawns an isolate (the decode benchmark of the tool package
/// chose this over a long-lived worker): the chunks go to it as
/// [TransferableTypedData] as they arrive, it parses and runs the
/// decoder, and `Isolate.exit` hands the `Result` back without a copy. A
/// body that fails (a cancel) kills that call's isolate. The decoder must
/// be sendable, as generated decoders are; one that is not makes
/// `Isolate.spawn` throw an `ArgumentError` at the caller.
final class OffIsolateDecoder {
  /// Creates the decoder.
  const OffIsolateDecoder();

  /// The result of [decode] on the JSON [body] of the response with [head]
  /// to [request].
  ///
  /// An `Exception` the decoder throws is thrown again here; an `Error` is
  /// a [DecodeWorkerError].
  Future<Result<T, E>> decode<T, E>(
    Stream<Uint8List> body,
    ResponseHead head,
    Result<T, E> Function(RawResponse response) decode,
    RequestMeta request,
  ) async {
    final replies = ReceivePort();
    final chunks = Completer<SendPort>();
    final reply = Completer<Object?>();
    final listening = replies.listen((message) {
      if (message is SendPort) return chunks.complete(message);
      if (!reply.isCompleted) reply.complete(message);
    });
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        _run<T, E>,
        _DecodeJob<T, E>(replies.sendPort, head, decode, request),
        onError: replies.sendPort,
        onExit: replies.sendPort,
        debugName: 'decode ${request.operation.operationId}',
      );
      final first = await Future.any([chunks.future, reply.future]);
      if (first case final SendPort port) {
        // ponytail: a body that stalls after the isolate answered (a parse
        // error) is still waited for chunk by chunk; cancel it here if that
        // ever matters.
        await for (final chunk in body) {
          if (reply.isCompleted) break;
          port.send(TransferableTypedData.fromList([chunk]));
        }
        port.send(null);
      }
      return _resultOf<T, E>(await reply.future, request);
    } finally {
      isolate?.kill(priority: Isolate.immediate);
      await listening.cancel();
      replies.close();
    }
  }

  /// The [Result] of the isolate's [reply]: the result itself, an
  /// `Exception` thrown again, or the error report of `onError` (or of an
  /// isolate that exited without a reply) as a [DecodeWorkerError].
  static Result<T, E> _resultOf<T, E>(Object? reply, RequestMeta request) =>
      switch (reply) {
        final Result<T, E> result => result,
        (final Exception exception, final String stackTrace) =>
          Error.throwWithStackTrace(
            exception,
            StackTrace.fromString(stackTrace),
          ),
        [final String message, final String? stackTrace] =>
          throw DecodeWorkerError(
            request.operation.operationId,
            message,
            stackTrace ?? '',
          ),
        _ => throw DecodeWorkerError(
          request.operation.operationId,
          'the isolate exited without a result',
          '',
        ),
      };

  /// The isolate's entry point: reads the chunks until a `null`, decodes
  /// them and exits with the result, or with an `Exception` the decoder
  /// threw and its stack trace. An `Error` reaches `onError`.
  static Future<void> _run<T, E>(_DecodeJob<T, E> job) async {
    final chunks = ReceivePort();
    job.replies.send(chunks.sendPort);
    final body = chunks
        .takeWhile((message) => message != null)
        .cast<TransferableTypedData>()
        .map((data) => data.materialize().asUint8List());
    final Result<T, E> result;
    try {
      result = await const JsonChunks().decode(
        body,
        job.head,
        job.decode,
        job.request,
      );
    } on Exception catch (e, stackTrace) {
      Isolate.exit(job.replies, (e, '$stackTrace'));
    }
    Isolate.exit(job.replies, result);
  }
}

/// What the decoding isolate gets: where to reply, the response head, the
/// decoder and the request it answers.
final class _DecodeJob<T, E> {
  const _DecodeJob(this.replies, this.head, this.decode, this.request);

  final SendPort replies;
  final ResponseHead head;
  final Result<T, E> Function(RawResponse response) decode;
  final RequestMeta request;
}
