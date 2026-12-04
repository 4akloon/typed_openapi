import '../client/call_options.dart';
import '../client/request_builder.dart';
import '../request/operation_request.dart';
import '../request/raw_response.dart';
import '../result/result.dart';
import 'response_decoding.dart';

/// What every attempt of one call shares and an interceptor never sees:
/// the operation's decoder and response kind, the call's options, and the
/// count of attempts.
final class CallContext<T, E> {
  /// Creates the context of a call whose response is read as
  /// [responseKind] and decoded with [decode].
  CallContext({
    required this.builder,
    required this.decoding,
    required this.decode,
    required this.responseKind,
    required this.options,
  });

  /// Builds and encodes the request of each attempt.
  final RequestBuilder builder;

  /// Reads and decodes the response of each attempt.
  final ResponseDecoding decoding;

  /// The operation's decoder.
  final Result<T, E> Function(RawResponse response) decode;

  /// How the response body is read.
  final ResponseKind responseKind;

  /// The call's options merged with the client's defaults.
  final CallOptions options;

  /// The attempts made so far, a `Next.respond` included.
  int attempts = 0;
}
