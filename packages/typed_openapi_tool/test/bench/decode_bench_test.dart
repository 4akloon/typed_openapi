import 'package:test/test.dart';
import 'package:typed_openapi_tool/src/bench/bench_body.dart';
import 'package:typed_openapi_tool/src/bench/decode_strategy.dart';

void main() {
  test('a bench body is within 5% of the size asked for', () {
    for (final size in [2048, 32768, 262144]) {
      final body = BenchBody.of(size);
      expect(body.length, inInclusiveRange(size, size * 1.05));
    }
  });

  for (final name in DecodeStrategy.names.skip(1)) {
    test('$name decodes the same models as inline', () async {
      final body = BenchBody.of(2048);
      final inline = await const InlineStrategy().decode(
        BenchBody.chunks(body),
      );
      final strategy = DecodeStrategy.named(name);
      await strategy.start();
      final run = await strategy.decode(BenchBody.chunks(body));
      final again = await strategy.decode(BenchBody.chunks(body));
      strategy.close();
      expect(run, isNotEmpty);
      expect(run, inline);
      expect(again, inline);
    });
  }
}
