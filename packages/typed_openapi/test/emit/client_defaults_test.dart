import 'package:test/test.dart';

import '../helpers/emit_fixture.dart';

void main() {
  group('the generated root takes default call options', () {
    final files = emitClient('petstore.yaml');
    final root = files.entries.singleWhere(
      (e) => e.value.contains('final PetsApi pets;'),
    );

    test('withTransport hands defaults to the pipeline', () {
      expect(
        root.value,
        contains('CallOptions defaults = const CallOptions()'),
      );
      expect(
        root.value,
        contains('ClientPipeline(transport: transport, defaults: defaults)'),
      );
    });

    test('the root imports CallOptions from the client package', () {
      expect(root.value, matches(RegExp(r'show[^;]*\bCallOptions\b')));
    });
  });
}
