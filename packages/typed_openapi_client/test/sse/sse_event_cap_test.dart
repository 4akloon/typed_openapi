import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/sse/sse_block_decoder.dart';
import 'package:typed_openapi_client/src/sse/sse_settings.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

/// The items of [chunks] decoded with a cap of [maxEventLength].
Future<List<SseItem<String>>> _items(
  List<String> chunks,
  int maxEventLength,
) => SseItemDecoder<String>(
  (m) => m.data,
  maxEventLength: maxEventLength,
).bind(Stream.fromIterable([for (final c in chunks) utf8.encode(c)])).toList();

void main() {
  test(
    'an event longer than the cap is a decode error and the next event decodes',
    () async {
      final items = await _items([
        'data: ${'x' * 40}\n\n',
        'data: short\n\n',
      ], 16);
      expect(items, hasLength(3));
      final error = items[0] as SseDecodeError<String>;
      expect(error.error.expected, 'an event of at most 16 characters');
      expect(error.error.actual, 'a longer event');
      expect((items[1] as SseEvent<String>).data, 'short');
      expect(items[2], isA<SseDisconnected<String>>());
    },
  );

  test('a line without an end past the cap does not grow the buffer', () async {
    SseBlockDecoder.peakBuffered = 0;
    final items = await _items(List.filled(1000, 'x' * 1024), 16 * 1024);
    expect(items, hasLength(2));
    expect(items[0], isA<SseDecodeError<String>>());
    expect(items[1], isA<SseDisconnected<String>>());
    expect(SseBlockDecoder.peakBuffered, lessThan(16 * 1024 + 1024));
  });

  test('the default cap is 1 MiB', () {
    expect(SseSettings.of(null).maxEventLength, 1048576);
    expect(
      SseSettings.of(const SseOptions(maxEventLength: 10)).maxEventLength,
      10,
    );
  });
}
