import 'dart:convert';
import 'dart:typed_data';

/// The JSON bodies the decode benchmark parses: a list of objects shaped
/// like a typical API response, the same bytes for the same size.
final class BenchBody {
  const BenchBody._();

  /// The size of the slices a body is delivered in, as a socket would.
  static const chunkSize = 16 * 1024;

  /// A JSON list of items of [bytes] bytes in UTF-8 (at least one item):
  /// items are added while they fit, then the last item's name is padded
  /// with ASCII to the exact size.
  static Uint8List of(int bytes) {
    final items = <Map<String, Object?>>[];
    var size = 1;
    for (var i = 0; ; i++) {
      final item = _item(i);
      final grown = size + utf8.encode(jsonEncode(item)).length + 1;
      if (grown > bytes && items.isNotEmpty) break;
      items.add(item);
      size = grown;
    }
    final last = items.last;
    last['name'] = '${last['name']}${'x' * (bytes - size).clamp(0, bytes)}';
    return Uint8List.fromList(JsonUtf8Encoder().convert(items));
  }

  /// [body] as a stream of [chunkSize] views, one per event-loop turn as
  /// a socket delivers them, so timers run between chunks.
  static Stream<Uint8List> chunks(Uint8List body) async* {
    for (var start = 0; start < body.length; start += chunkSize) {
      await Future<void>.delayed(Duration.zero);
      yield Uint8List.sublistView(
        body,
        start,
        start + chunkSize < body.length ? start + chunkSize : body.length,
      );
    }
  }

  static Map<String, Object?> _item(int i) => {
    'id': i,
    'name': 'Item number $i, ім\'я',
    'email': 'user$i@example.com',
    'createdAt': '2026-12-04T10:${(i % 60).toString().padLeft(2, '0')}:00Z',
    'status': const ['active', 'paused', 'deleted'][i % 3],
    'address': {
      'city': 'Kyiv',
      'street': 'Khreshchatyk $i',
      if (i.isEven) 'zip': '01001',
    },
    'tags': ['t${i % 7}', 'group-${i % 5}'],
    if (i % 4 != 0) 'score': i / 3,
  };
}
