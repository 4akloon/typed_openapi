import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:typed_openapi_client/typed_openapi_client.dart';

import 'bench_model.dart';

/// Parses a JSON body from chunks as they arrive and decodes it into
/// [BenchItem]s at the end.
final class ChunkParser {
  /// Creates a parser with nothing read.
  ChunkParser() {
    _input = const Utf8Decoder()
        .fuse(const JsonDecoder())
        .startChunkedConversion(
          ChunkedConversionSink<Object?>.withCallback(
            (values) => _value = values.single,
          ),
        );
  }

  /// The message that ends a body sent to an isolate.
  static const done = 'done';

  // Set in the constructor body.
  late final Sink<List<int>> _input;
  Object? _value;

  /// Parses the next [chunk].
  void add(List<int> chunk) => _input.add(chunk);

  /// Takes one message of an isolate: a chunk (bytes or
  /// `TransferableTypedData`) is parsed, [done] returns true.
  bool take(Object? message) {
    switch (message) {
      case final Uint8List chunk:
        add(chunk);
      case final TransferableTypedData chunk:
        add(chunk.materialize().asUint8List());
      case done:
        return true;
    }
    return false;
  }

  /// Ends the body and decodes the items.
  List<Object?> close() {
    _input.close();
    return JsonReader.listOf(JsonReader.objectOf(BenchItem.fromJson))(_value);
  }
}
