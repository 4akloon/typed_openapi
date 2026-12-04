import 'dart:convert';

import 'package:test/test.dart';
import 'package:typed_openapi_client/src/request/body_encoder.dart';
import 'package:typed_openapi_client/typed_openapi_client.dart';

const _create = OperationInfo(
  operationId: 'create',
  method: 'POST',
  pathTemplate: '/pets',
);

final class _Pet {
  const _Pet(this.name);

  final String name;

  Map<String, Object?> toJson() => {'name': name, 'tags': <String>[]};
}

Future<String> _text(Object? body, {String? contentType}) async {
  final encoded = BodyEncoder(() => 'b').encode(
    OperationRequest(_create, body: body, contentType: contentType),
  );
  final bytes = await encoded!.read().expand((chunk) => chunk).toList();
  return utf8.decode(bytes);
}

void main() {
  for (final value in <Object?>[
    {'a': 1, 'ü': 'ї😀'},
    [1.5, null, true],
    'text',
    null,
  ]) {
    test('$value is written as the bytes jsonEncode gives', () async {
      expect(
        await _text(value, contentType: 'application/json'),
        jsonEncode(value),
      );
    });
  }

  test('a JsonBody is written as the bytes jsonEncode gives', () async {
    const pet = _Pet('Rex ї');
    expect(
      await _text(
        JsonBody(pet, (p) => p.toJson()),
        contentType: 'application/json',
      ),
      jsonEncode(pet.toJson()),
    );
  });

  test('a JsonBody without a JSON content type is still JSON text', () async {
    expect(await _text(JsonBody('x', (v) => v)), '"x"');
  });
}
